--!strict
local core = require("@dev/board/core")
local limits = require("@dev/board/limits")
local box = require("@dev/cmd/box")
local claims = require("@dev/board/claims")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local hash = require("@dev/hash")
local http = require("@dev/http")
local inbox = require("@dev/board/inbox")
local json = require("@dev/json")
local keychain = require("@dev/board/keychain")
local passlock = require("@dev/board/passlock")
local pombcomment = require("@dev/board/pombcomment")
local pombretry = require("@dev/board/pombretry")
local pombroles = require("@dev/board/pombroles")
local review = require("@dev/board/review")
local runtime = require("@dev/runtime")
local secretref = require("@dev/board/secretref")
local shape = require("@dev/shape")
local store = require("@dev/board/store")
local tokenfile = require("@dev/board/tokenfile")

---A decoded JSON object whose values are not checked yet, or a request body.
type Doc = { read [string]: unknown }

---Narrow a decoded value to an object.
---@param value the decoded value
---@return the value when it is a table, nil otherwise
local function object(value: unknown): Doc?
    if type(value) ~= "table" then
        return nil
    end

    -- A table was proved by type(), and a string key reads nil or a value from any table
    return value :: Doc
end

---Collect the objects of a decoded list, leaving out the entries that are no table.
---@param value the decoded list
---@return the objects in order
local function rows(value: unknown): { Doc }
    local found: { Doc } = {}
    for _, item in ipairs(shape.items(value)) do
        local row = object(item)
        if row then
            found[#found + 1] = row
        end
    end
    return found
end

---Write each entry of a decoded list as a string.
---@param value the decoded list
---@return the entries in order, empty when the value is no table
local function names_of(value: unknown): { string }
    local names: { string } = {}
    for _, name in ipairs(shape.items(value)) do
        names[#names + 1] = tostring(name)
    end
    return names
end

---Turn the json.null sentinel into nil.
---@param value the decoded value
---@return the value, nil for a null
local function present(value: unknown): unknown
    return json.present(value)
end

local UNAUTHORIZED = 401
local ISSUED_VARIABLE = "DEV_BOARD_TOKEN"
local ISSUED_REFUSED = "The issued token in DEV_BOARD_TOKEN was refused by Pomb."
local ISSUED_BAD = "DEV_BOARD_TOKEN holds a token that is not plain text."
local FILE_BAD = "The token file for DEV_AGENT holds a token that is not plain text."
local FILE_REFUSED = "The role token file for DEV_AGENT was refused by Pomb."
local FILE_EXPIRED =
    "The role token file for DEV_AGENT expired. Mint it again with `dev board token mint`."
local AGENT_VARIABLE = "DEV_AGENT"
local KEY_VARIABLE = "DEV_AGENT_KEY"
local KEY_MISSING =
    "The agent key has no token file. It expired, it was revoked or its handle is wrong."
local KEY_EXPIRED = "The agent key expired."
local KEY_BAD = "The agent key file holds a token that is not plain text."
local KEY_REFUSED = "The agent key was refused by Pomb."
local ROLES_LIST_PATH = pombroles.ROLES_PATH
local FORM_TYPE = "application/x-www-form-urlencoded"
local CHILDREN_PATH = "/api/v1/auth/tokens/children"
local CONFLICT = 409
local LIMIT_REACHED = "wip_limit_reached"
local NOT_FOUND = 404
local UNKNOWN_ROLE = pombroles.CODES.UNKNOWN_ROLE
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
local RATE_DEFAULT_SECONDS = 1
local RATE_PAUSE_SECONDS = 5
---The retries and seconds of waiting a 429 may cost a request.
local RATE_BUDGET = { retries = 3, total_seconds = 10 }
---The retries and seconds of waiting a 429 may cost a mint.
local MINT_BUDGET = { retries = 30, total_seconds = 60 }
local TIMED_OUT = 124
local TOKEN_PATTERN = "^[%w%._~%+/=-]+$"
local ENTRY_PATTERN = "^[%w_./][%w_. /-]*$"
local URL_PATTERN = "^https?://[%w%.%-]+:?%d*[%w%._~/%-]*$"
local CHILD_UNSET = { "BASH_ENV", "ENV", "PS4", "VERBOSE" }
local HTTP_ERROR = 400
local TOP = 0
local COMMENT_KIND = core.ACTOR.AGENT
local ACTORS: { [string]: string } = { user = core.ACTOR.HUMAN, api_token = core.ACTOR.AGENT }
local BAD_REF = "Set [board.pomb] %s in ~/.config/dev/config.toml to a reference that starts with"
    .. " pass:, keychain:, age:, env:, file: or sops:."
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
local PERMISSION_DENIED = pombroles.CODES.PERMISSION_DENIED
local EXCEEDS_GRANT = pombroles.CODES.EXCEEDS_GRANT
local QUOTA_EXCEEDED = pombroles.CODES.QUOTA_EXCEEDED
local TOKEN_EXPIRED = "token_expired"
local WHOAMI_PATH = "/api/v1/auth/whoami"
local PERMISSIONS_PATH = "/api/v1/auth/permissions"
local ROLES_PATH = "/api/v1/agent-roles/standard"
local CARD_LOCKED = "card_locked"
local LINKS_DELETE = "links.delete"
local SUBTASKS_DELETE = "subtasks.delete"
local ATTACHMENTS_REPLACE = "attachments.replace"
local NEEDS_ADMIN_REPLACE = "Pomb refused the replace. The token lacks Pomb's attachments.replace "
    .. "permission, which only the Admin preset holds unless the owner adds it."
local ROLES_GRANT = "roles.grant"
local ROLES_UNREADABLE = "roles.unreadable"
local SEATS_MANAGE = "seats.manage"
local ADMIN = "admin"
local ALL_BOARDS = "all"
local NEEDS_LEAD_LANE = "Making a lane needs swimlanes.create, which only the lead token holds. "
    .. "Set [board.pomb] lead_token in ~/.config/dev/config.toml, "
    .. "then run `dev board init` without `--admin`."
local function checks_definition(): Doc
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

type CardField = {
    ---the field's label
    label: string,
    ---the field's kind
    kind: string,
    ---the words the field offers
    options: { string },
}

---The definitions of the allow, tests and files card fields, by name
local CARD_FIELDS: { [string]: CardField } = {
    [core.ALLOW_FIELD] = { label = "Allow", kind = "multiselect", options = core.ALLOW_WORDS },
    [core.TESTS_FIELD] = { label = "Tests", kind = "multiline", options = {} },
    [core.FILES_FIELD] = { label = "Files", kind = "multiline", options = {} },
}

---Pomb over its HTTP API, through `dev.http`.
---
---The token comes from a secret store and goes only in the Authorization header, so it
---is in no argument list, no environment variable, no file and no output.
local M = {}

---The most hours Pomb lets a role token live.
M.MAX_TOKEN_HOURS = 8

---The keys of the standard agent roles a board grants.
M.STANDARD_ROLE_KEYS = { "planner", "implementer", "reviewer", "verifier", "release", "lead" }

---The standard agent roles that review work, by name
M.REVIEW_ROLES = { REVIEWER = "reviewer", VERIFIER = "verifier" }

export type Reason = "bad_url"

local Reasons: { BAD_URL: "bad_url" } = { BAD_URL = "bad_url" }
M.Reason = Reasons

export type Opts = {
    ---the server's base URL
    url: string,
    ---a `pass:`, `keychain:`, `age:`, `env:`, `file:` or `sops:` reference, unneeded when
    ---`authorize` gives a token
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

type Column = core.BoardColumn

type Lane = core.BoardLane

type Detail = {
    ---the board's id
    id: string,
    ---the columns in board order
    columns: { Column },
    ---the lanes in board order
    swimlanes: { Lane },
    ---the key of the card field that names a stacked card's blocker, nil when the board sends none
    stacking_field: string?,
}

export type Failure = {
    ---why the request failed
    reason: core.TransportReason,
    ---what the reason names: url and code, or status
    detail: core.TransportDetail,
    ---the refusal text it wrote, without its closing period
    text: string,
}

export type TokenFailure = {
    ---why the token could not be read
    reason: core.TransportReason,
    ---what the reason names
    detail: core.TransportDetail,
}

type BackendFields = {
    ---the `[board.columns]` map the runner resolves into `stages`
    column_map: { [string]: string }?,
    ---the project root the board's config lives under
    root: string?,
    ---the column set of this run, which the runner sets before a command
    stages: core.Stages?,
    ---whether the board keeps time entries, false on a local board
    timed: boolean?,
    ---the server, token reference and board name
    __opts: Opts,
    ---the token, nil until the first request
    __secret: string?,
    ---decoded export per board id, held 2 seconds and dropped by any write or wait
    __exports: { [string]: { at: number, doc: Doc } }?,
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
    ---the retries and seconds of waiting a 429 may cost, nil for the budget of an ordinary request
    __rate: { retries: number, total_seconds: number }?,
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

-- The instance table starts empty and takes the declared fields, which the analyzer cannot follow
export type Backend = typeof(setmetatable({} :: BackendFields, Backend))

local function header_value(headers: { [string]: string }?, name: string): string?
    for key, value in pairs(headers or {}) do
        if type(key) == "string" and key:lower() == name then
            return value
        end
    end
    return nil
end

local function listed(items: { string }, word: string): boolean
    for _, item in ipairs(items) do
        if item == word then
            return true
        end
    end
    return false
end

local function denied(doc: Doc, role: string?): (string, core.TransportReason, core.TransportDetail)
    local permission = shape.text(present(doc.permission)) or "needed"
    local board_id = shape.text(present(doc.board_id))
    local detail: core.TransportDetail = {
        permission = permission,
        board_id = board_id,
        role = role,
    }
    local reason: core.TransportReason = if board_id
        then core.TransportReason.UNASSIGNED
        else core.TransportReason.DENIED
    return core.transport_refusal(reason, detail), reason, detail
end

---Curl exit codes that mean the host could not be reached
local CURL_UNRESOLVED: { [number]: boolean } = { [5] = true, [6] = true, [7] = true }
local CURL_TIMED_OUT = 28
---Statuses a gateway answers with while Pomb is down
local GATEWAY_STATUSES = pombretry.GATEWAY_STATUSES
local FAILURES_KEPT = 8
local SEEN_PREFIX_CHARS = core.SEEN_PREFIX_CHARS
local DESCRIPTION_UPDATED = "description_updated"
local HISTORY_COMMENT = "comment"
local COMMENT_ADDED = "comment_added"

---Tell whether a failure means Pomb could not be asked, as opposed to Pomb
---refusing the request.
---
---A request that never left the machine is unreachable: a password store that is locked
---or slow, or a request that could not resolve or connect (curl exit 5, 6 or 7). A
---timeout, a gateway error and a page that is not JSON may have followed an
---applied change, so they count only for a change that is safe to apply twice.
---Any other answer is a refusal.
---@param failure what `Backend:failure` returned
---@param idempotent whether the change may be applied twice without harm
---@return whether the change may wait for a later sync
function M.unreachable(failure: core.TransportFailure?, idempotent: boolean?): boolean
    if type(failure) ~= "table" then
        return false
    end
    local Reason = core.TransportReason
    local reason = failure.reason
    local detail: core.TransportDetail = failure.detail or {}
    local code, status = detail.code, detail.status
    if reason == Reason.PASS_TIMEOUT or reason == Reason.PASS_ENTRY then
        return true
    elseif reason == Reason.UNREACHABLE then
        return (code ~= nil and CURL_UNRESOLVED[code] == true)
            or (idempotent == true and code == CURL_TIMED_OUT)
    elseif reason == Reason.REFUSED then
        return idempotent == true and status ~= nil and GATEWAY_STATUSES[status] == true
    end
    return reason == Reason.UNREADABLE and idempotent == true
end

---Tokens already read in this process, by `pass` entry.
local tokens: { [string]: string } = {}
---Entry -> true when the token came from the macOS Keychain.
local from_keychain: { [string]: boolean } = {}

local function entry_of(ref: string?): string?
    local entry = if type(ref) == "string" then ref:match("^pass:(.+)$") else nil
    if entry and entry:find(ENTRY_PATTERN) and not entry:find("..", 1, true) then
        return entry
    end
    return nil
end

---The role token the file for the current `DEV_AGENT` holds.
---@return the token, nil when there is no agent name or no file
---@return why the file is not usable
local function filed(): (string?, string?)
    local name = dev_os.getenv(AGENT_VARIABLE)
    if not name or name == "" then
        return nil, nil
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
    return found.token, nil
end

---Read the token of the agent key `--agent-key` names, from the file of its handle.
---@return the token, nil when no key is named
---@return why the key is not usable
local function keyed(): (string?, string?)
    local handle = dev_os.getenv(KEY_VARIABLE)
    if not handle or handle == "" then
        return nil, nil
    end
    local found = tokenfile.read(handle)
    if not found then
        return nil, KEY_MISSING
    end
    if found.expires > 0 and found.expires <= os.time() then
        return nil, KEY_EXPIRED
    end
    if not found.token:find(TOKEN_PATTERN) then
        return nil, KEY_BAD
    end
    return found.token, nil
end

---The role token a lead issued, from `DEV_BOARD_TOKEN`.
---@return the token, nil when the variable is unset or empty
---@return why the token is not usable
local function issued(): (string?, string?)
    local value = dev_os.getenv(ISSUED_VARIABLE)
    if not value or value == "" then
        return nil, nil
    end
    if not value:find(TOKEN_PATTERN) then
        return nil, ISSUED_BAD
    end
    return value, nil
end

---Read the worker token from a `pass:`, `keychain:`, `age:`, `env:`, `file:` or `sops:` reference,
---without a prompt.
---
---A locked password store fails at once instead of waiting for a pinentry. For a `pass:`
---reference on a machine with `security`, the Keychain answers first and the store is read only
---on a miss. Those reads queue on one lock shared by every process, and a process reads each
---reference once.
---@param ref the reference, such as `pass:<entry>`
---@param setting the `[board.pomb]` setting the reference came from, `token` when nil
---@return the token
---@return why it could not be read
---@return the reason and detail, nil when the reference is bad
function M.token(ref: string?, setting: string?): (string?, string?, TokenFailure?)
    local other = secretref.of(ref)
    if other then
        return secretref.read(other)
    end
    local entry = entry_of(ref)
    if not entry then
        return nil, BAD_REF:format(setting or "token"), nil
    end
    if tokens[entry] then
        return tokens[entry], nil, nil
    end
    local token, code, source = passlock.read(entry)
    local Reason = core.TransportReason
    if code == TIMED_OUT then
        return nil,
            core.transport_refusal(Reason.PASS_TIMEOUT),
            { reason = Reason.PASS_TIMEOUT, detail = {} }
    elseif code ~= 0 then
        local detail: core.TransportDetail = { entry = entry }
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
    return token, nil, nil
end

---Forget a token that came from the Keychain, to send the next read to the password store.
---@param ref the `pass:<entry>` reference, the only one the Keychain holds
---@return whether the cached item was deleted and the token forgotten
local function forget(ref: string?): boolean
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
---@return the backend
---@return one of `Reason` when the options are not usable
function M.new(opts: Opts): (Backend?, Reason?)
    if type(opts.url) ~= "string" or not opts.url:find(URL_PATTERN) then
        return nil, M.Reason.BAD_URL
    end
    local url = opts.url:gsub("/+$", "")
    opts.url = url
    opts.setting = opts.setting or "token"
    local fields: BackendFields = { __opts = opts }
    return setmetatable(fields, Backend), nil
end

function Backend.describe(self: Backend): string
    return "pomb " .. self.__opts.name
end

---Build the link that opens a card on the host.
---@param id the card id
---@return the card's page on the host
function Backend.card_url(self: Backend, id: string): string
    return self.__opts.url .. "/t/" .. id
end

---@private
---@param method the HTTP method
---@param path the path under the server's URL
---@param body the JSON body, or the raw bytes to send as `application/octet-stream`
---@param fence the owner fence to send as `If-Owner-Fence`
---@param seconds the whole request's time limit, 30 when nil
---@param file a file to send as the `file` part of a multipart body, in place of a JSON body
---@param save a file to write a successful answer's body to, in place of decoding it
---@param form true to send a string body as a form and to take an answer that is no JSON as empty
---@param gateways how many times a GET was sent again after a gateway status, 0 when nil
---@return the decoded answer
---@return why the call failed
---@return the HTTP status when pomb refused the call
---@return the decoded body of a refused call
function Backend.__request(
    self: Backend,
    method: string,
    path: string,
    body: (Doc | string)?,
    fence: number?,
    seconds: number?,
    file: string?,
    save: string?,
    form: boolean?,
    gateways: number?
): (unknown?, string?, number?, unknown?)
    if method ~= "GET" then
        self.__exports = nil
    end
    local secret = self.__secret
    if not secret then
        local token: string?
        local message: string?
        local why: TokenFailure?
        local configured = self.__opts.lead or self.__opts.standing
        token, message = keyed()
        if message then
            return nil, message, nil, nil
        end
        if token then
            self.__issued = KEY_REFUSED
        else
            if not configured then
                token, message = issued()
            end
            if message then
                return nil, message, nil, nil
            end
            self.__issued = token and ISSUED_REFUSED or nil
        end
        if not token and not configured then
            token, message = filed()
            if message then
                return nil, message, nil, nil
            end
            self.__issued = token and FILE_REFUSED or nil
            self.__filed = token ~= nil
        end
        if not token then
            token, message, why = M.token(self.__opts.token, self.__opts.setting)
        end
        if not token then
            if why then
                self:__record(why.reason, why.detail, message or "")
            end
            return nil, message, nil, nil
        end
        secret = token
        self.__secret = token
    end

    -- A missing token returns before here, which the analyzer cannot follow
    local bearer = secret :: string
    local headers: { [string]: string } = { Authorization = "Bearer " .. bearer }
    if type(body) == "string" then
        headers["Content-Type"] = if form then FORM_TYPE else "application/octet-stream"
    elseif not file then
        headers["Content-Type"] = "application/json"
    end
    if fence then
        headers["If-Owner-Fence"] = string.format("%d", fence)
    end
    local payload: string?
    if type(body) == "string" then
        payload = body
    elseif body then
        payload = assert(json.encode(body))
    end
    local answer, why, kind = http.request({
        method = method,
        url = self.__opts.url .. path,
        headers = headers,
        body = payload,
        file = file,
        timeout = seconds or REQUEST_SECONDS,
        connect_timeout = CONNECT_SECONDS,
    })
    if not answer then
        self.__limited = nil
        return nil,
            self:__refuse(
                core.TransportReason.UNREACHABLE,
                { url = self.__opts.url, code = core.curl_exit(kind), reason = why }
            ),
            nil,
            nil
    end
    local status, text = answer.status, answer.body
    if save and status < HTTP_ERROR then
        if not fs.write(save, text) then
            self.__limited = nil
            return nil,
                self:__refuse(
                    core.TransportReason.UNREACHABLE,
                    { url = self.__opts.url, code = CURL_WRITE_FAILED }
                ),
                nil,
                nil
        end
        text = ""
    end
    local gateway_nap = pombretry.nap(method, status, gateways or 0)
    if gateway_nap then
        self.__limited = nil
        dev_os.nap(gateway_nap)
        return self:__request(
            method,
            path,
            body,
            fence,
            seconds,
            file,
            save,
            form,
            (gateways or 0) + 1
        )
    end
    local hint = header_value(answer.headers, RETRY_AFTER)
    local doc: unknown
    if text == "" then
        doc = true
    else
        doc = json.decode(text)
    end
    if doc == nil and (form or pombretry.refused(method, status)) then
        doc = {}
    end
    if doc == nil then
        self.__limited = nil
        return nil, self:__refuse(core.TransportReason.UNREADABLE), nil, nil
    end
    if status ~= TOO_MANY_REQUESTS then
        self.__limited = nil
    end
    local code = shape.field(doc, "code")
    local waits = code == TOO_MANY_WAITS
    if status == TOO_MANY_REQUESTS and not waits then
        local pause = self:__cooldown(tonumber(hint) or tonumber(shape.field(doc, "retry_after")))
        if pause then
            dev_os.nap(pause)
            return self:__request(method, path, body, fence, seconds, file, save, form)
        end
    end
    local expired = status == UNAUTHORIZED and code == TOKEN_EXPIRED
    if expired and self.__filed and not self.__reread then
        self.__reread = true
        local fresh = filed()
        if fresh and fresh ~= self.__secret then
            self.__secret = fresh
            return self:__request(method, path, body, fence, seconds, file, save, form)
        end
    end
    local refused_text = self.__issued
    if status == UNAUTHORIZED and refused_text then
        local message: string = refused_text
        if expired and refused_text ~= KEY_REFUSED then
            message = self:__refuse(core.TransportReason.EXPIRED, { status = status })
        else
            self:__record(core.TransportReason.REFUSED, { status = status }, message)
        end
        return nil, message, status, doc
    end
    if status == UNAUTHORIZED and not self.__healed and forget(self.__opts.token) then
        self.__healed = true
        self.__secret = nil
        return self:__request(method, path, body, fence, seconds, file, save, form)
    end
    if expired then
        return nil, self:__refuse(core.TransportReason.EXPIRED, { status = status }), status, doc
    end
    if status == FORBIDDEN and code == PERMISSION_DENIED then
        local message, reason, detail = denied(object(doc) or {}, self:__role())
        detail.status = status
        self:__record(reason, detail, message)
        return nil, message, status, doc
    end
    if status == FORBIDDEN and code == EXCEEDS_GRANT then
        local role = self:__role()
        if role then
            local action = shape.text(shape.field(doc, "action"))
                or shape.text(shape.field(doc, "permission"))
                or shape.text(shape.field(doc, "message"))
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
    if status == FORBIDDEN and code == CARD_LOCKED then
        return nil,
            self:__refuse(
                core.TransportReason.LOCKED,
                { message = shape.text(shape.field(doc, "message")), status = status }
            ),
            status,
            doc
    end
    if status >= HTTP_ERROR then
        local detail = shape.text(shape.field(doc, "message")) or "no message"
        return nil,
            self:__refuse(core.TransportReason.REFUSED, { status = status, message = detail }),
            status,
            doc
    end
    return doc, nil, nil, nil
end

---Call `__request` for an answer that has to be a JSON object.
---@private
---@param method the HTTP method
---@param path the path under the server's URL
---@param body the JSON body
---@param fence the owner fence to send as `If-Owner-Fence`
---@return the decoded object
---@return why the call failed
---@return the HTTP status when pomb refused the call
---@return the decoded body of a refused call
function Backend.__object(
    self: Backend,
    method: string,
    path: string,
    body: Doc?,
    fence: number?
): (Doc?, string?, number?, unknown?)
    local reply, message, status, answer = self:__request(method, path, body, fence)
    if not reply then
        return nil, message, status, answer
    end
    local doc = object(reply)
    if doc == nil then
        return nil, self:__refuse(core.TransportReason.UNREADABLE), status, answer
    end
    return doc, nil, status, answer
end

---Call `__request` for an answer that has to be a JSON list.
---@private
---@param method the HTTP method
---@param path the path under the server's URL
---@return the objects of the decoded list
---@return why the call failed
function Backend.__rows(self: Backend, method: string, path: string): ({ Doc }?, string?)
    local reply, message = self:__request(method, path)
    if not reply then
        return nil, message
    end
    if type(reply) ~= "table" then
        return nil, self:__refuse(core.TransportReason.UNREADABLE)
    end
    return rows(reply), nil
end

---Say why a call failed, when the message starts with the text a failed request wrote.
---@param message the refusal text a call returned
---@return the reason and its detail, nil when the message came from somewhere else
function Backend.failure(self: Backend, message: string?): core.TransportFailure?
    if type(message) ~= "string" then
        return nil
    end
    for _, failure in ipairs(self.__held or {}) do
        if message:sub(1, #failure.text) == failure.text then
            return { reason = failure.reason, detail = failure.detail }
        end
    end
    return nil
end

---Return the failures of the latest requests, shared with the backends made for other boards.
---@private
---@return the failures, newest first
function Backend.__hold(self: Backend): { Failure }
    local held = self.__held or {}
    self.__held = held
    return held
end

---Remember why a request failed, so a later request cannot erase it.
---@private
---@param reason the fixed reason
---@param detail what the reason names
---@param message the refusal text written for it
function Backend.__record(
    self: Backend,
    reason: core.TransportReason,
    detail: core.TransportDetail?,
    message: string
)
    local held = self:__hold()
    local text = message:gsub("%.$", "")
    table.insert(held, 1, { reason = reason, detail = detail or {}, text = text })
    held[FAILURES_KEPT + 1] = nil
end

---Record why a request failed and write the refusal text for it.
---@private
---@param reason the fixed reason
---@param detail what the reason names
---@return the refusal text
function Backend.__refuse(
    self: Backend,
    reason: core.TransportReason,
    detail: core.TransportDetail?
): string
    local message = core.transport_refusal(reason, detail)
    self:__record(reason, detail, message)
    return message
end

---Pick how long to wait before sending a request again after a 429.
---@private
---@param hint the seconds Pomb asked for, nil when it gave none
---@return the wait, nil when the retries or the total wait are used up
function Backend.__cooldown(self: Backend, hint: number?): number?
    local spent = self.__limited or { tries = 0, waited = 0 }
    local allowed = self.__rate or RATE_BUDGET
    local pause = math.min(math.max(hint or RATE_DEFAULT_SECONDS, 0), RATE_PAUSE_SECONDS)
    if spent.tries >= allowed.retries or spent.waited + pause > allowed.total_seconds then
        self.__limited = nil
        return nil
    end
    self.__limited = { tries = spent.tries + 1, waited = spent.waited + pause }
    return pause
end

---Read the token's role name from whoami, once, and only for a refusal.
---@private
---@return the role name, or nil when the token has none
function Backend.__role(self: Backend): string?
    local known = self.__who
    if known ~= nil then
        return known or nil
    end
    self.__who = false
    local who = self:__request("GET", WHOAMI_PATH)
    self.__who = shape.text(shape.field(who, "role_name")) or false
    return self.__who or nil
end

type Drift = core.Drift

export type Who = core.Who

---Read the credential behind the token in use from whoami.
---@return the credential, never its token, nil when nothing was read
---@return why nothing was read
---@return the reason nothing was read, from a closed set
function Backend.whoami(self: Backend): (Who?, string?, core.WhoamiReason?)
    local reply, message = self:__request("GET", WHOAMI_PATH)
    if not reply then
        return nil, message, core.whoami_reason(self:failure(message))
    end
    local doc = object(reply)
    if doc == nil then
        return nil,
            core.transport_refusal(core.TransportReason.UNREADABLE),
            core.WhoamiReason.UNAVAILABLE
    end
    local boards: { string } = {}
    for _, entry in ipairs(shape.items(doc.boards)) do
        local named = if type(entry) == "table" then shape.field(entry, "name") else entry
        boards[#boards + 1] = shape.text(present(named)) or "?"
    end
    local drift: Drift? = nil
    local moved = object(doc.drift)
    if moved then
        drift = { beyond = names_of(moved.beyond), lacks = names_of(moved.lacks) }
    end
    local setting = self.__opts.setting or "token"
    if self.__issued == ISSUED_REFUSED then
        setting = ISSUED_VARIABLE
    elseif self.__issued == FILE_REFUSED then
        setting = "role token file"
    elseif self.__issued == KEY_REFUSED then
        setting = "agent key"
    end
    return {
        setting = setting,
        name = shape.text(present(doc.name)) or "?",
        kind = shape.text(present(doc.kind)) or "?",
        scope = shape.text(present(doc.scope)) or "?",
        role = shape.text(present(doc.role_name)),
        preset = shape.text(present(doc.preset)),
        drift = drift,
        label = shape.text(present(doc.label)),
        issuer = shape.text(shape.field(doc.parent_token, "name")),
        expires = tonumber(doc.expires_at),
        boards = if doc.boards == "all" then "all" else boards,
        permissions = names_of(doc.permissions),
        all = doc.all == true,
        issues_roots = doc.issues_roots == true,
    },
        nil,
        nil
end

export type Permission = core.Permission

---Read the permission catalog, which any token may read.
---@return every entry, in Pomb's order, nil when nothing was read
---@return why nothing was read
function Backend.permissions(self: Backend): ({ Permission }?, string?)
    local doc, message = self:__request("GET", PERMISSIONS_PATH)
    if not doc then
        return nil, message
    end
    if #shape.items(doc) == 0 then
        return nil, core.transport_refusal(core.TransportReason.UNREADABLE)
    end
    local catalog: { Permission } = {}
    for _, entry in ipairs(rows(doc)) do
        catalog[#catalog + 1] = {
            name = shape.text(present(entry.name)) or "?",
            group = shape.text(present(entry.group)) or "?",
            presets = names_of(entry.presets),
        }
    end
    return catalog, nil
end

function Backend.__stages(self: Backend): core.Stages
    return self.stages or core.stages()
end

function Backend.__load(self: Backend): (boolean?, string?)
    if self.__detail then
        return true, nil
    end
    local boards, message = self:__request("GET", "/api/boards")
    if not boards then
        return nil, message
    end
    if type(boards) ~= "table" then
        return nil, self:__refuse(core.TransportReason.UNREADABLE)
    end
    local id: string?
    for _, entry in ipairs(rows(boards)) do
        if entry.name == self.__opts.name then
            id = shape.text(entry.id)
        end
    end
    if not id then
        return nil, self:__missing()
    end
    local reply
    reply, message = self:__request("GET", "/api/boards/" .. id)
    if not reply then
        return nil, message
    end
    local detail = object(reply)
    if detail == nil then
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
    local colors: { [string]: string } = {}
    local values: { [string]: string } = {}
    local ids: { [string]: string } = {}
    for _, color in ipairs(rows(palette)) do
        local color_id = shape.text(color.id)
        if color_id then
            local label = shape.text(color.label)
            if label then
                colors[color_id] = label
            end
            local value = shape.text(color.value)
            if value then
                values[color_id] = value
                ids[value] = color_id
            end
        end
    end
    local columns: { Column } = {}
    for _, row in ipairs(rows(detail.columns)) do
        local column_id, name = shape.text(row.id), shape.text(row.name)
        if column_id and name then
            local stage = shape.text(row.stage)
            columns[#columns + 1] = {
                id = column_id,
                name = name,
                is_done = row.is_done == true,
                gate_pending = row.gate_pending == true,
                stage = if stage ~= "" then stage else nil,
            }
        end
    end
    local lanes: { Lane } = {}
    for _, row in ipairs(rows(detail.swimlanes)) do
        local lane_id, name = shape.text(row.id), shape.text(row.name)
        if lane_id and name then
            lanes[#lanes + 1] = { id = lane_id, name = name, archived = row.archived == true }
        end
    end
    self.__colors, self.__values, self.__ids = colors, values, ids
    local stacking = shape.text(present(detail.stacking_field))
    self.__detail = {
        id = shape.text(detail.id) or id,
        columns = columns,
        swimlanes = lanes,
        stacking_field = if stacking ~= "" then stacking else nil,
    }
    return true, nil
end

---Read the board's detail, which `__load` has to have read.
---@param self the backend
---@return the board's detail
local function detail_of(self: Backend): Detail
    local detail = self.__detail
    if detail == nil then
        error("the board's detail is read before `__load` succeeded", 2)
    end
    return detail
end

function Backend.__column_id(self: Backend, name: string): string?
    for _, column in ipairs(detail_of(self).columns) do
        if column.name:lower() == name:lower() then
            return column.id
        end
    end
    return nil
end

function Backend.__column_done(self: Backend, id: string?): boolean
    for _, column in ipairs(detail_of(self).columns) do
        if column.id == id then
            return column.is_done == true
        end
    end
    return false
end

function Backend.done_columns(self: Backend): ({ string }?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local names: { string } = {}
    for _, column in ipairs(detail_of(self).columns) do
        if column.is_done == true then
            names[#names + 1] = column.name
        end
    end
    return names, nil
end

---Name the column that holds the waiting stage in the board already loaded, found by that stage
---and never by its name.
---@return the column's name, nil when the board has none or is not loaded
function Backend.waiting_column(self: Backend): string?
    if not self.__detail then
        return nil
    end
    for _, column in ipairs(detail_of(self).columns) do
        if column.stage == core.WAITING_STAGE then
            return column.name
        end
    end
    return nil
end

---Name the column flagged `gate_pending` in the board already loaded, which Pomb allows on one
---column at most.
---@return the column's name, nil when the board flags none or is not loaded
function Backend.gate_column(self: Backend): string?
    if not self.__detail then
        return nil
    end
    for _, column in ipairs(detail_of(self).columns) do
        if column.gate_pending == true then
            return column.name
        end
    end
    return nil
end

---Name the key of the card field that names a stacked card's blocker in the board already loaded.
---
---A board whose detail has no `stacking_field` key reads as one with none set.
---@return the field's key, nil when the board has none or is not loaded
function Backend.stacking_field(self: Backend): string?
    local detail = self.__detail
    return if detail then detail.stacking_field else nil
end

function Backend.__column_name(self: Backend, id: string?): string
    for _, column in ipairs(detail_of(self).columns) do
        if column.id == id then
            return column.name
        end
    end
    return "?"
end

---Name the lane a task sits in, for a board that holds more than one lane.
---@private
---@param id the task's swimlane id
---@return the lane's name, nil on a one-lane board or an unknown lane
function Backend.__lane_name(self: Backend, id: string?): string?
    local lanes = detail_of(self).swimlanes
    if #lanes < 2 then
        return nil
    end
    for _, lane in ipairs(lanes) do
        if lane.id == id then
            return lane.name
        end
    end
    return nil
end

---Find the id of a lane by name.
---@private
---@param name the lane's name
---@return the lane's id, nil when the board has no such lane
function Backend.__lane_id(self: Backend, name: string): string?
    for _, lane in ipairs(detail_of(self).swimlanes) do
        if lane.name:lower() == name:lower() then
            return lane.id
        end
    end
    return nil
end

---Report whether a lane is archived.
---@private
---@param id the lane's id
---@return whether the board's lane list marks the lane archived
function Backend.__archived(self: Backend, id: string?): boolean
    for _, lane in ipairs(detail_of(self).swimlanes) do
        if lane.id == id then
            return lane.archived == true
        end
    end
    return false
end

function Backend.lanes(self: Backend): ({ string }?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local names: { string } = {}
    local lanes = detail_of(self).swimlanes
    if #lanes > 1 then
        for _, lane in ipairs(lanes) do
            names[#names + 1] = lane.name
        end
    end
    return names, nil
end

local function actor_name(who: unknown): string?
    if type(who) ~= "table" then
        return nil
    end
    local kind = shape.field(who, "kind")
    if kind == core.ACTOR.AGENT then
        return shape.text(shape.field(who, "name"))
    elseif kind == core.ACTOR.HUMAN then
        return "member " .. tostring(shape.field(who, "id"))
    end
    return nil
end

local function holder(task: Doc): string?
    local owner = object(task.owner)
    if owner == nil then
        return nil
    end
    local name = actor_name(owner.holder)
    if name == nil or owner.live == false then
        return nil
    end
    local expires = present(owner.lease_expires_at)
    if type(expires) == "string" then
        -- A format that is no `*t` or `!*t` makes os.date give a string
        local now = os.date(UTC_STAMP, store.now()) :: string
        if expires:sub(1, STAMP_CHARS) <= now then
            return nil
        end
    end
    return name
end

local function last_holder(task: Doc): string?
    local owner = object(task.owner)
    return owner and actor_name(owner.holder)
end

local function runs_of(task: Doc, key: string): { string }
    local runs: { string } = {}
    for _, row in ipairs(shape.items(shape.field(task.fields, key))) do
        local run = shape.field(row, core.CHECKS_RUN)
        if type(run) == "string" then
            runs[#runs + 1] = run
        end
    end
    return runs
end

local function field_names(task: Doc, key: string): { string }
    local value = shape.field(task.fields, key)
    if type(value) == "string" then
        return core.names(value)
    end
    return core.names(shape.words(value))
end

local function table_rows(runs: { string }): { { [string]: string } }
    local table_of: { { [string]: string } } = {}
    for index, run in ipairs(runs) do
        table_of[index] = { [core.CHECKS_RUN] = run }
    end
    return table_of
end

function Backend.__fields(self: Backend, id: string): ({ Doc }?, string?)
    local fields, message = self:__request("GET", "/api/boards/" .. id .. "/fields")
    if not fields then
        return nil, message
    end
    return rows(fields), nil
end

function Backend.has_field(self: Backend, key: string): (boolean?, string?)
    local cached = self.__field_keys
    if cached then
        return cached[core.field_key(key)] == true, nil
    end
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local fields
    fields, message = self:__fields(detail_of(self).id)
    if not fields then
        return nil, message
    end
    local keys: { [string]: boolean } = {}
    for _, row in ipairs(fields) do
        local field_key = shape.text(row.key)
        if field_key then
            keys[field_key] = true
        end
    end
    self.__field_keys = keys
    return keys[core.field_key(key)] == true, nil
end

---Read the outcomes of a task row.
---
---A missing or null `subtasks` is a card with none.
---@param task the task row of the export
---@return the outcomes dev could read
---@return whether every entry of `subtasks` was an outcome in a list
local function outcomes_of(task: Doc): ({ core.Outcome }, boolean)
    local outcomes: { core.Outcome } = {}
    local subtasks = present(task.subtasks)
    if subtasks == nil then
        return outcomes, true
    end
    local entries = shape.items(subtasks)

    -- type() proved a table before next reads it, and a table with no first entry is no list
    if
        type(subtasks) ~= "table" or (entries[1] == nil and next(subtasks :: { unknown }) ~= nil)
    then
        return outcomes, false
    end
    local readable = true
    for _, sub in ipairs(entries) do
        local name = shape.text(shape.field(sub, "name"))
        if name then
            outcomes[#outcomes + 1] = {
                id = tostring(shape.field(sub, "id")),
                name = name,
                done = shape.field(sub, "done") == true,
            }
        else
            readable = false
        end
    end
    return outcomes, readable
end

local function epic_counts(task: Doc): { done: number, total: number }?
    local total = shape.number(task.children_total) or 0
    if task.kind ~= core.Kind.EPIC and total == 0 then
        return nil
    end
    return { done = shape.number(task.children_done) or 0, total = total }
end

---Read the fence of the claim a task row holds.
---@param task the task row
---@return the fence of the owner lease or of the claim, nil when none is live
local function claim_fence_of(task: Doc): number?
    if holder(task) == nil then
        return nil
    end
    local fence = shape.number(present(shape.field(task.owner, "fence")))
    return fence or shape.number(present(task.claim_fence))
end

---Name the key the board gives a custom field, the same on every call of this backend.
---@private
---@param name one of the card field names
---@return the key on the wire
function Backend.__field_key(self: Backend, name: string): string
    local keys = self.__keys or {}
    self.__keys = keys
    local key = keys[name]
    if not key then
        key = core.field_key(name)
        keys[name] = key
    end
    return key
end

---Name the prefix another tool gave a card's checks field when none sits under the configured key.
---@param task the task row
---@param key the configured key of the checks field
---@return the other prefix, the first in order when several, nil when the card holds none
local function foreign_prefix(task: Doc, key: string): string?
    local fields = task.fields
    if type(fields) ~= "table" or present(shape.field(fields, key)) ~= nil then
        return nil
    end
    local found: string? = nil
    for name, value in pairs(fields) do
        local prefix = if type(name) == "string"
            then name:match(`^(.+)%.{core.CHECKS_FIELD}$`)
            else nil
        if prefix and present(value) ~= nil and (found == nil or prefix < found) then
            found = prefix
        end
    end
    return found
end

---Say that a card's checks sit under another prefix than the configured one.
---@param other the prefix the card's checks sit under
---@param key the configured key of the checks field
---@return the sentence naming both prefixes
local function mismatch_sentence(other: string, key: string): string
    local configured = key:sub(1, #key - #core.CHECKS_FIELD - 1)
    return `The card's checks sit under the prefix "{other}", but dev reads the prefix "{configured}", so set board.pomb.field_prefix to the one the other tool on the board uses.`
end

function Backend.__card(self: Backend, task: Doc): core.Card
    local outcomes, readable = outcomes_of(task)
    local checks_key = self:__field_key(core.CHECKS_FIELD)
    local other = foreign_prefix(task, checks_key)
    local colors, values = self.__colors or {}, self.__values or {}
    local color_id = shape.text(present(task.color_id))
    local due_at = shape.text(task.due_at)
    local stacking_key = self:stacking_field()
    return {
        stacking = if stacking_key then shape.text(shape.field(task.fields, stacking_key)) else nil,
        epic = epic_counts(task),
        due = if due_at then due_at:match("^%d%d%d%d%-%d%d%-%d%d") else nil,
        kind = if task.kind == core.Kind.EPIC then core.Kind.EPIC else core.Kind.TASK,
        checks = runs_of(task, checks_key),
        prefix_mismatch = if other then mismatch_sentence(other, checks_key) else nil,
        allow = field_names(task, self:__field_key(core.ALLOW_FIELD)),
        tests = field_names(task, self:__field_key(core.TESTS_FIELD)),
        files = field_names(task, self:__field_key(core.FILES_FIELD)),
        action = shape.text(shape.field(task.fields, self:__field_key(core.ACTION_FIELD))),
        outcomes = outcomes,
        outcomes_unreadable = not readable,
        claimant = holder(task),
        last_holder = last_holder(task),
        claim_fence = claim_fence_of(task),
        id = shape.text(task.id) or "",
        name = shape.text(task.name) or "",
        column = self:__column_name(shape.text(task.column_id)),
        lane = self:__lane_name(shape.text(present(task.swimlane_id))),
        done = self:__column_done(shape.text(task.column_id)),
        size = core.size(if color_id then colors[color_id] else nil),
        color = if color_id then values[color_id] or "unknown" else nil,
        labels = shape.words(task.labels),
        description = shape.text(present(task.description)),
    }
end

---Read a board's export, reusing it for 2 seconds unless a write or a wait drops it.
---@private
---@param id the board's id
---@return the decoded export, shared by every reader
---@return why the call failed
function Backend.__export(self: Backend, id: string): (Doc?, string?)
    local exports = self.__exports or {}
    self.__exports = exports
    local held = exports[id]
    if held and os.time() - held.at < EXPORT_FRESH_SECONDS then
        return held.doc, nil
    end
    local reply, message = self:__request("GET", "/api/boards/" .. id .. "/export-data")
    if not reply then
        return nil, message
    end
    local doc = object(reply)
    if doc == nil then
        return nil, self:__refuse(core.TransportReason.UNREADABLE)
    end
    exports[id] = { at = os.time(), doc = doc }
    return doc, nil
end

---Read the tasks of the board's paged list, which carries the outcomes and the colour but leaves
---out the description.
---@private
---@param id the board's id
---@param columns the ids of the columns to read one by one, the whole board when nil
---@return the tasks of every page
---@return why a page could not be read
function Backend.__summaries(self: Backend, id: string, columns: { string }?): ({ Doc }?, string?)
    local tasks: { Doc } = {}
    local filters: { string } = {}
    for _, column_id in ipairs(columns or { "" }) do
        filters[#filters + 1] = if column_id == "" then "" else "&column_id=" .. column_id
    end
    for _, filter in ipairs(filters) do
        local cursor: string?
        repeat
            local page, message = self:__request(
                "GET",
                "/api/boards/"
                    .. id
                    .. "/tasks?limit="
                    .. SUMMARY_LIMIT
                    .. filter
                    .. (cursor and "&cursor=" .. cursor or "")
            )
            if not page then
                return nil, message
            end
            for _, task in ipairs(rows(shape.field(page, "items"))) do
                tasks[#tasks + 1] = task
            end
            cursor = shape.text(present(shape.field(page, "next_cursor")))
        until cursor == nil
    end
    return tasks, nil
end

---Name the ids of the columns a read of the paged list covers.
---@private
---@param opts the options `cards` was given
---@return the ids, nil when the read covers the whole board
---@return why a named column is no column
function Backend.__scope(self: Backend, opts: core.CardsOpts?): ({ string }?, string?)
    local named = opts and opts.column
    if named then
        local id = self:__column_id(named)
        if not id then
            return nil, core.transport_refusal(core.TransportReason.NO_COLUMN, { name = named })
        end
        return { id }, nil
    end
    if not (opts and opts.open) then
        return nil, nil
    end
    local ids: { string } = {}
    for _, column in ipairs(detail_of(self).columns) do
        if not column.is_done then
            ids[#ids + 1] = column.id
        end
    end
    return ids, nil
end

function Backend.cards(self: Backend, opts: core.CardsOpts?): ({ core.Card }?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local detail = detail_of(self)
    local source: { Doc }?
    local scope: { string }?
    scope, message = self:__scope(opts)
    if message then
        return nil, message
    end
    if opts and (opts.summary or scope) then
        source, message = self:__summaries(detail.id, scope)
    else
        local doc: Doc?
        doc, message = self:__export(detail.id)
        source = if doc then rows(doc.tasks) else nil
    end
    if not source then
        return nil, message
    end
    local order: { [string]: number } = {}
    for index, column in ipairs(detail.columns) do
        order[column.id] = index
    end
    local lanes: { [string]: number } = {}
    for index, lane in ipairs(detail.swimlanes) do
        lanes[lane.id] = index
    end
    local skip_archived = opts and opts.skip_archived
    local tasks: { Doc } = {}
    for _, task in ipairs(source) do
        if not skip_archived or not self:__archived(shape.text(present(task.swimlane_id))) then
            tasks[#tasks + 1] = task
        end
    end
    table.sort(tasks, function(a: Doc, b: Doc): boolean
        local column_a, column_b = shape.text(a.column_id), shape.text(b.column_id)
        local oa = if column_a then order[column_a] or math.huge else math.huge
        local ob = if column_b then order[column_b] or math.huge else math.huge
        if oa ~= ob then
            return oa < ob
        end
        local lane_a = shape.text(present(a.swimlane_id))
        local lane_b = shape.text(present(b.swimlane_id))
        local la = if lane_a then lanes[lane_a] or math.huge else math.huge
        local lb = if lane_b then lanes[lane_b] or math.huge else math.huge
        if la ~= lb then
            return la < lb
        end
        return (shape.number(a.position) or 0) < (shape.number(b.position) or 0)
    end)
    local cards: { core.Card } = {}
    for _, task in ipairs(tasks) do
        cards[#cards + 1] = self:__card(task)
    end
    return cards, nil
end

function Backend.card(self: Backend, id: string): (core.Card?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local task
    task, message = self:__object("GET", "/api/tasks/" .. id)
    if not task then
        return nil, message
    end
    return self:__card(task), nil
end

function Backend.entered(self: Backend): ({ [string]: string }?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local times: { [string]: string } = {}
    local cursor: string?
    repeat
        local page
        page, message = self:__object(
            "GET",
            "/api/boards/"
                .. detail_of(self).id
                .. "/tasks?limit="
                .. PAGE_LIMIT
                .. (cursor and "&cursor=" .. cursor or "")
        )
        if not page then
            return nil, message
        end
        for _, task in ipairs(rows(page.items)) do
            local task_id, entered =
                shape.text(task.id), shape.text(present(task.column_entered_at))
            if task_id and entered then
                times[task_id] = entered
            end
        end
        cursor = shape.text(present(page.next_cursor))
    until cursor == nil
    return times, nil
end

---@param column the column's name
---@param opts the options `next` was given
function Backend.next(self: Backend, column: string, opts: core.NextOpts?): (core.Card?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local id = self:__column_id(column)
    if not id then
        return nil, core.transport_refusal(core.TransportReason.NO_COLUMN, { name = column })
    end
    local ready_filter = if column == self:__stages().ready then "&ready=true" else ""
    local filters: { string } = { "" }
    local lanes = detail_of(self).swimlanes
    if opts and opts.lane then
        local lane_id = self:__lane_id(opts.lane)
        if not lane_id then
            return nil, core.transport_refusal(core.TransportReason.NO_LANE, { name = opts.lane })
        end
        filters[1] = "&swimlane_id=" .. lane_id
    elseif #lanes > 1 then
        filters = {}
        for _, lane in ipairs(lanes) do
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
    return nil, nil
end

---Find the first card a runner may take in one column, within one lane filter.
---@private
---@param id the column's id
---@param scope the query filters to add, and whether the column is Ready
---@param opts the options `next` was given
---@return the first card that may be taken
---@return why the board could not be read
function Backend.__next_in(
    self: Backend,
    id: string,
    scope: { filter: string, ready: boolean },
    opts: core.NextOpts?
): (core.Card?, string?)
    local filter, ready = scope.filter, scope.ready
    local label = opts and opts.label
    local message: string?
    local cursor: string?
    repeat
        local query = "/api/boards/"
            .. detail_of(self).id
            .. "/tasks?limit=50&claimed=false"
            .. filter
            .. "&column_id="
            .. id
        if cursor then
            query = query .. "&cursor=" .. cursor
        end
        local page
        page, message = self:__object("GET", query)
        if not page then
            return nil, message
        end
        for _, item in ipairs(rows(page.items)) do
            local item_id = shape.text(item.id)
            if item_id == nil then
                continue
            end
            local task
            task, message = self:__object("GET", "/api/tasks/" .. item_id)
            if not task then
                return nil, message
            end
            local card = self:__card(task)
            local links
            links, message = self:links(item_id)
            if not links then
                return nil, message
            end
            local blocked
            blocked, message = self:__blocked(links)
            if blocked == nil then
                return nil, message
            end
            if
                not self:__archived(shape.text(present(task.swimlane_id)))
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
                    return card, nil
                end
                comments, message = self:comments(item_id)
                if not comments then
                    return nil, message
                end
                if not core.open_question(comments) then
                    return card, nil
                end
            end
        end
        cursor = shape.text(present(page.next_cursor))
    until not cursor
    return nil, nil
end

---Report whether a card outside Done blocks a card.
---A blocker that cannot be read counts as blocking.
---@param id the card id
---@param except the id of a blocker to leave out, none when unset
---@return whether the card is blocked
---@return the open blocker's id, or the message when nil
function Backend.blocked(self: Backend, id: string, except: string?): (boolean?, string?)
    local links, message = self:links(id)
    if not links then
        return nil, message
    end
    return self:__blocked(links, except)
end

---Report whether `blocked_by` links hold a card: a linked card holds it unless it is in Done or
---Release, where it is already on trunk, and a card that cannot be read holds it too.
---@param links the links the card holds
---@param except the id of a blocker to leave out, none when unset
---@return whether a link holds the card
---@return the open blocker's id, or with nil the message
function Backend.__blocked(
    self: Backend,
    links: { core.Link },
    except: string?
): (boolean?, string?)
    for _, link in ipairs(links) do
        if link.kind == "blocked_by" and not (except and not link.board and link.id == except) then
            local target: core.Card?
            local stages = self:__stages()
            if link.board then
                local home, why = self:other_board(link.board)
                if not home then
                    return nil, why
                end
                target = home:card(link.id)
                local finished = home:done_columns() or {}
                stages = core.stages(self.column_map, finished, nil, core.gate_of(home))
            else
                local ok, message = self:__load()
                if not ok then
                    return nil, message
                end
                local task, why, status = self:__object("GET", "/api/tasks/" .. link.id)
                if task then
                    target = self:__card(task)
                elseif status ~= NOT_FOUND then
                    return nil, why
                end
            end
            if not target or not (target.done or target.column == stages.release) then
                return true, if link.board then link.board .. ":" .. link.id else link.id
            end
        end
    end
    return false, nil
end

function Backend.__color_id(self: Backend, color: string): (string?, string?)
    local id = (self.__ids or {})[color]
    if not id then
        return nil, core.transport_refusal(core.TransportReason.NO_COLOUR, { name = color })
    end
    return id, nil
end

---Find the open card named `name`.
---@param name the name of the card
---@return the open card of that name, nil when there is none
---@return why the cards could not be read
---@private
function Backend.__open_named(self: Backend, name: string): (core.Card?, string?)
    local cards, message = self:cards({ open = true })
    if not cards then
        return nil, message
    end
    for _, open in ipairs(cards) do
        if open.name == name and not open.done then
            return open, nil
        end
    end
    return nil, nil
end

function Backend.add(
    self: Backend,
    name: string,
    column: string,
    opts: core.AddOpts?
): (core.Card?, string?, boolean?)
    local ok, message = self:__load()
    if not ok then
        return nil, message, nil
    end
    if opts and opts.once then
        local open
        open, message = self:__open_named(name)
        if message then
            return nil, message, nil
        end
        if open then
            return open, nil, true
        end
    end
    local id = self:__column_id(column)
    if not id then
        return nil, core.transport_refusal(core.TransportReason.NO_COLUMN, { name = column }), nil
    end
    local outcomes = opts and opts.outcomes or {}
    local final = id
    local stages = self:__stages()
    if #outcomes > 0 and column == stages.ready then
        id = self:__column_id(stages.backlog)
        if not id then
            return nil,
                core.transport_refusal(core.TransportReason.NO_COLUMN, { name = stages.backlog }),
                nil
        end
    end
    local body: { [string]: unknown } = { name = name, column_id = id }
    if opts and opts.lane then
        local lane_id = self:__lane_id(opts.lane)
        if not lane_id then
            return nil,
                core.transport_refusal(core.TransportReason.NO_LANE, { name = opts.lane }),
                nil
        end
        body.swimlane_id = lane_id
    end
    if opts and opts.epic then
        body.kind = core.Kind.EPIC
    end
    if opts and opts.color then
        local color_id
        color_id, message = self:__color_id(opts.color)
        if not color_id then
            return nil, message, nil
        end
        body.color_id = color_id
    end
    if opts and opts.description then
        body.description = opts.description
    end
    local wanted = if opts then shape.field(opts, "labels") else nil
    local labels = if wanted then shape.words(wanted) else nil
    local locking = labels ~= nil and listed(labels, core.NEEDS_HUMAN)
    if labels and not locking then
        body.labels = labels
    end
    if opts and opts.checks and #opts.checks > 0 then
        body.fields = { [core.field_key(core.CHECKS_FIELD)] = table_rows(opts.checks) }
    end
    local made_task
    made_task, message = self:__object("POST", "/api/tasks", body)
    if not made_task then
        return nil, message, nil
    end
    local task: { [string]: unknown } = {}
    for key, value in made_task do
        task[key] = value
    end
    local task_id = shape.text(task.id)
    if task_id == nil then
        return nil, self:__refuse(core.TransportReason.UNREADABLE), nil
    end
    local subtasks: { { [string]: unknown } } = {}
    task.subtasks = subtasks
    for index, text in ipairs(outcomes) do
        local made
        made, message =
            self:__object("POST", "/api/tasks/" .. task_id .. "/subtasks", { name = text })
        if not made then
            local unlabelled = "."
            if locking and labels and not self:set_labels(task_id, labels) then
                unlabelled = ". Its labels were not set either. Run `dev board label` on it."
            end
            return nil,
                task_id:sub(1, core.MIN_PREFIX)
                    .. " was added to "
                    .. column
                    .. " but outcome "
                    .. index
                    .. " of "
                    .. #outcomes
                    .. " was not: "
                    .. (message or "")
                    .. unlabelled,
                nil
        end
        subtasks[index] = { id = made.id, name = text, done = false }
    end
    if final ~= id then
        local moved
        moved, message = self:move(task_id, column)
        if not moved then
            return nil,
                task_id:sub(1, core.MIN_PREFIX)
                    .. " was added to "
                    .. stages.backlog
                    .. " with its outcomes but the move to "
                    .. column
                    .. " failed. Pomb's error was "
                    .. (message or "")
                    .. ".",
                nil
        end
        task.column_id = final
    end
    if locking and labels then
        local labelled
        labelled, message = self:set_labels(task_id, labels)
        if not labelled then
            return nil,
                task_id:sub(1, core.MIN_PREFIX)
                    .. " was added to "
                    .. column
                    .. " but its labels were not set. Run `dev board label` on it. "
                    .. "Pomb's error was "
                    .. (message or "")
                    .. ".",
                nil
        end
        task.labels = labels
    end
    return self:__card(task), nil, nil
end

function Backend.note(
    self: Backend,
    id: string,
    body: string,
    fence: number?,
    opts: core.NoteOpts?
): (boolean?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local made
    made, message = self:__request("POST", "/api/tasks/" .. id .. "/comments", {
        body = if opts and opts.agent
            then core.with_agent(body, dev_os.getenv(AGENT_VARIABLE))
            else body,
        kind = opts and opts.kind or COMMENT_KIND,
        author = opts and opts.author,
    }, fence)
    if not made then
        return nil, message
    end
    return true, nil
end

function Backend.log_time(
    self: Backend,
    id: string,
    minutes: number,
    role: string,
    note: string?
): (boolean?, string?)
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
    return true, nil
end

---Name the date `days` away from a calendar date, counted from noon to survive a change of clocks.
---@param year the year
---@param month the month
---@param date the day of the month
---@param days how many days to move, negative for earlier
local function shifted_date(year: number, month: number, date: number, days: number): string
    local noon = os.time({ year = year, month = month, day = date, hour = 12 })

    -- A format that is no `*t` or `!*t` makes os.date give a string
    return os.date("%Y-%m-%d", noon + days * SECONDS_PER_DAY) :: string
end

---Read the number a pattern captured as digits.
---@param word the captured digits
---@return the number, 0 for a capture the pattern did not make
local function digits(word: string?): number
    return tonumber(word) or 0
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
        local sign, offset_hour, offset_minute = (tail or ""):match("^([+-])(%d%d):(%d%d)$")
        if not sign then
            return nil
        end
        local offset = digits(offset_hour) * 60 + digits(offset_minute)
        local utc = digits(hour) * 60 + digits(minute) - (if sign == "+" then offset else -offset)
        shift = math.floor(utc / MINUTES_PER_DAY)
    end
    return shifted_date(digits(year), digits(month), digits(date), shift)
end

function Backend.time_entries(
    self: Backend,
    day: string
): ({ { minutes: number, role: string? } }?, string?)
    -- Resolve the board
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end

    -- Widen the window by a day each side so the server's local dates never cut the UTC day
    local year, month, date = day:match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
    local from = shifted_date(digits(year), digits(month), digits(date), -1)
    local to = shifted_date(digits(year), digits(month), digits(date), 1)

    -- Read the log page by page and keep the entries that started on the UTC day
    local found: { { minutes: number, role: string? } } = {}
    local offset = 0
    repeat
        local page
        page, message = self:__object(
            "GET",
            `/api/timer/log?board_id={id}&from={from}&to={to}&limit={TIME_PAGE}&offset={offset}`
        )
        if not page then
            return nil, message
        end
        for _, entry in ipairs(rows(page.entries)) do
            local started, minutes = shape.text(entry.started_at), shape.number(entry.minutes)
            if started and minutes and utc_date(started) == day then
                found[#found + 1] = { minutes = minutes, role = shape.text(entry.role) }
            end
        end
        offset = offset + TIME_PAGE
    until not page.has_more
    return found, nil
end

function Backend.seat_verdict(
    self: Backend,
    id: string,
    seat: string,
    name: string,
    verdict: string,
    revision: string
): (boolean?, string?, core.SeatReason?)
    local ok, message = self:__load()
    if not ok then
        return nil, message, nil
    end
    local base = "/api/tasks/" .. id .. "/seats"
    local taken, status, doc, add_refused
    taken, message, status, doc = self:__request("POST", base .. "/take", {
        seat = seat,
        name = name,
    })
    if not taken and status == NOT_FOUND and shape.field(doc, "message") == NO_SEAT then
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
        local code = shape.field(doc, "code")
        if code then
            local text = if type(message) == "string" then message else ""
            message = string.format("%s (%s)", text, tostring(code))
        end
        return nil, message, nil
    end
    local answered
    answered, message = self:__request("POST", base .. "/verdict", {
        seat = seat,
        name = name,
        verdict = verdict,
        revision = revision,
    })
    if not answered then
        return nil, message, nil
    end
    return true, nil, nil
end

function Backend.seats(self: Backend, id: string): ({ core.Seat }?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local task
    task, message = self:__object("GET", "/api/tasks/" .. id)
    if not task then
        return nil, message
    end
    local seats: { core.Seat } = {}
    for _, seat in ipairs(rows(task.seats)) do
        local name = shape.text(json.present(seat.name))
        if name then
            seats[#seats + 1] = {
                name = name,
                holder = actor_name(seat.holder),
                role = shape.text(json.present(seat.role)),
                verdict = shape.text(seat.verdict),
                revision = shape.text(json.present(seat.revision)),
            }
        end
    end
    return seats, nil
end

function Backend.reset_seat(
    self: Backend,
    id: string,
    seat: string
): (boolean?, string?, string?, core.Seat?)
    local held, message = self:seats(id)
    if not held then
        return nil, message, nil, nil
    end
    local previous: core.Seat?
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
            return nil, message, if status == FORBIDDEN then SEATS_MANAGE else nil, nil
        end
    end
    made, message, status = self:__request("POST", base, { name = seat, role = SEAT_ROLE })
    if not made then
        if previous then
            message = (message or "") .. " The seat was dropped, and the next review adds it back."
        end
        return nil, message, if status == FORBIDDEN then SEATS_MANAGE else nil, nil
    end
    return true, nil, nil, previous
end

function Backend.escalate(
    self: Backend,
    id: string,
    tier: string,
    reason: string,
    fence: number?
): (boolean?, string?)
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
    return true, nil
end

function Backend.ask(
    self: Backend,
    id: string,
    question: core.Ask,
    fence: number?
): (boolean?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local choices: { { label: string, column_id: string } }?
    for index, choice in ipairs(question.choices) do
        local column = self:__column_id(choice.column)
        if not column then
            return nil, "Choice " .. index .. " names " .. choice.column .. ", which is no column."
        end
        local menu = choices or {}
        choices = menu
        menu[index] = { label = choice.label, column_id = column }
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
    return true, nil
end

---Compare the choices of two questions.
---@param first the first question
---@param other the second question
---@return whether both menus hold the same labels and columns
local function same_menu(first: core.Question?, other: core.Question?): boolean
    local mine = if first then first.choices else {}
    local theirs = if other then other.choices else {}
    if #mine ~= #theirs then
        return false
    end
    for index, choice in ipairs(mine) do
        local mate = theirs[index]
        if choice.label ~= mate.label or choice.column_id ~= mate.column_id then
            return false
        end
    end
    return true
end

---List each open question's id prefix and text.
---@param open the open question comments
---@return the entries, comma separated
local function listed_questions(open: { core.Comment }): string
    local texts: { string } = {}
    for index, comment in ipairs(open) do
        local asked = comment.question
        texts[index] = comment.id:sub(1, core.MIN_PREFIX)
            .. ' "'
            .. tostring(asked and asked.text)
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
---@return whether the label is gone and the note posted
---@return message why it failed
function Backend.__answer_unasked(
    self: Backend,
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
    local labels: { string } = {}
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
    local text = `Owner's answer: {how}, quote: {quote}`
    done, message = self:note(id, text, fence, { kind = core.NoteKind.DECISION })
    if not done then
        local prefix = id:sub(1, core.MIN_PREFIX)
        local post = `Post the answer with: dev board note {prefix} --kind decision TEXT`
        return nil, `{message} The label is gone. {post}`
    end
    return true, nil
end

---Refuse an answer to a question the description changed under, unless the caller saw it.
---
---The history keeps a `description_updated` event for each change and at most 500 events, so a
---history whose oldest event is newer than the question cannot say what changed since.
---@param id the card id
---@param open the questions the answer settles
---@param seen the caller's prefix of the description's sha256, nil when it passed none
---@return whether the answer may go through
---@return why it may not
---@private
function Backend.__bind(
    self: Backend,
    id: string,
    open: { core.Comment },
    seen: string?
): (boolean?, string?)
    -- Let a caller through who names the current description
    local current: string?
    if seen then
        local card, message = self:card(id)
        if not card then
            return nil, message
        end
        current = hash.sha256(card.description or "")
        if #seen >= SEEN_PREFIX_CHARS and current:sub(1, #seen) == seen:lower() then
            return true, nil
        end
    end
    local events, why = self:history(id)
    if not events then
        return nil, why
    end

    -- Find when the oldest question was asked
    local asked: number?
    local asked_text = ""
    for _, comment in ipairs(open) do
        local at = box.parse_time(comment.at)
        if at and (not asked or at < asked) then
            asked, asked_text = at, comment.at
        end
    end

    -- Find the newest description change and the oldest event the history kept
    local changed: number?
    local changed_text = ""
    local oldest: number?
    for _, event in ipairs(events) do
        local at = box.parse_time(event.at)
        if at and event.kind ~= HISTORY_COMMENT and event.kind ~= COMMENT_ADDED then
            oldest = if oldest then math.min(oldest, at) else at
            if event.kind == DESCRIPTION_UPDATED and (not changed or at > changed) then
                changed, changed_text = at, event.at
            end
        end
    end
    local reason: string
    if not asked then
        reason =
            "The question's time is unreadable, so dev cannot tell whether the description changed since."
    elseif changed and changed > asked then
        reason =
            `The description changed at {changed_text}, after the question was asked at {asked_text}.`
    elseif not oldest or oldest > asked then
        reason =
            `Pomb keeps no history event as old as the question, asked at {asked_text}, so dev cannot tell whether the description changed since.`
    else
        return true, nil
    end

    -- Name the description the caller must have read
    local digest: string
    if current then
        digest = current
    else
        local card, message = self:card(id)
        if not card then
            return nil, message
        end
        digest = hash.sha256(card.description or "")
    end
    local prefix = digest:sub(1, SEEN_PREFIX_CHARS)
    return nil,
        `{reason} The description's sha256 starts {prefix}. Read the card, then answer again with --seen {prefix}.`
end

---Name a stored answer in words.
---@param given the answer a question holds
---@return the choice number or the other text
local function stored_words(given: { choice: number?, other: string? }): string
    if given.choice then
        return `choice {given.choice}`
    end
    return `other text {given.other}`
end

---Read the answered questions again and check each stores the answer that was sent.
---@param id the card id
---@param open the questions the answer settled
---@param answer the choice or other text that was sent
---@param quote the quote that was sent
---@param cause what the POST reported when Pomb sent no reply, nil when Pomb accepted it
---@return the stored answers, nil when one question does not store the answer it was sent
---@return why one does not
---@private
function Backend.__read_back(
    self: Backend,
    id: string,
    open: { core.Comment },
    answer: { choice: number?, other: string? },
    quote: string?,
    cause: string?
): ({ core.AnswerReceipt }?, string?)
    local lead = if cause then `{cause} Pomb sent no reply.` else "Pomb accepted the answer."
    local comments, message = self:comments(id)
    if not comments then
        return nil,
            `{lead} Reading the question again failed, so dev cannot tell what is stored: {message}`
    end
    local receipts: { core.AnswerReceipt } = {}
    for _, asked in ipairs(open) do
        local short = asked.id:sub(1, core.MIN_PREFIX)
        local given: core.Question? = nil
        for _, comment in ipairs(comments) do
            if comment.id == asked.id then
                given = comment.question
            end
        end
        local stored = given and given.answer
        if not stored then
            if cause then
                return nil,
                    `{lead} Question {short} is still open, so the answer did not land. Nothing was posted twice, so answer again to retry.`
            end
            return nil, `{lead} Question {short} reads back open, so the answer is not stored.`
        end
        if stored.choice ~= answer.choice or stored.other ~= answer.other then
            return nil,
                `{lead} Question {short} stores {stored_words(stored)}, not the {stored_words(
                    answer
                )} that was sent.`
        end
        if quote ~= nil and stored.quote ~= quote then
            return nil,
                `{lead} Question {short} stores the quote {tostring(stored.quote)}, not the quote that was sent.`
        end
        receipts[#receipts + 1] = {
            id = asked.id,
            answered_by = stored.answered_by,
            answered_at = stored.answered_at,
            recovered = cause ~= nil,
        }
    end
    return receipts, nil
end

---Record an owner or role answer on the open questions it settles.
---@param id the card id
---@param answer the choice or other text
---@param quote the owner's words
---@param fence the claim's fence
---@param question the prefix of the one open question to answer, nil for every open question
---@param seen a prefix of the current description's sha256, which lets a changed card through
---@return the stored answers, read back, nil when Pomb did not store the answer
---@return why it did not
function Backend.answer(
    self: Backend,
    id: string,
    answer: { choice: number?, other: string? },
    quote: string?,
    fence: number?,
    question: string?,
    seen: string?
): ({ core.AnswerReceipt }?, string?)
    local comments, message = self:comments(id)
    if not comments then
        return nil, message
    end
    local open: { core.Comment } = {}
    for _, comment in ipairs(comments) do
        if comment.question and not present(comment.question.answer) then
            open[#open + 1] = comment
        end
    end
    if #open == 0 then
        local posted, why = self:__answer_unasked(id, comments, answer, quote, fence)
        if not posted then
            return nil, why
        end
        return {}, nil
    end
    if question then
        local wanted = question:lower()
        local matched: { core.Comment } = {}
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
    local bound
    bound, message = self:__bind(id, open, seen)
    if not bound then
        return nil, message
    end
    for _, comment in ipairs(open) do
        local done, status
        done, message, status = self:__request(
            "POST",
            "/api/tasks/" .. id .. "/comments/" .. comment.id .. "/answer",
            { choice = answer.choice, other = answer.other, quote = quote },
            fence
        )
        if not done then
            if status ~= nil and not GATEWAY_STATUSES[status] then
                return nil, message
            end
            return self:__read_back(id, open, answer, quote, message or "Pomb did not answer.")
        end
    end
    return self:__read_back(id, open, answer, quote, nil)
end

---Return a history row's old or new value, or nil when it is unset.
---@param value a decoded old or new value of a history row
---@return the value, or nil when it is null or `(none)`
local function unset(value: unknown): string?
    local text = shape.text(present(value))
    if text == "(none)" then
        return nil
    end
    return text
end

function Backend.history(self: Backend, id: string): ({ core.HistoryEvent }?, string?)
    local events: { Doc } = {}
    local cursor: string?
    repeat
        local page, message = self:__object(
            "GET",
            "/api/tasks/" .. id .. "/history" .. (cursor and "?cursor=" .. cursor or "")
        )
        if not page then
            return nil, message
        end
        local items = rows(page.rows)
        for _, row in ipairs(items) do
            events[#events + 1] = row
        end
        cursor = if #items > 0 then shape.text(present(page.next_cursor)) else nil
    until cursor == nil
    local found: { core.HistoryEvent } = {}
    for index = #events, 1, -1 do
        local row = events[index]
        local kind = shape.text(present(row.kind)) or ""
        if kind ~= COMMENT_ADDED then
            local user = shape.text(present(row.user)) or "unknown"
            local actor, token = user:match("^(.-) %((.*)%)$")
            found[#found + 1] = {
                at = shape.text(present(row.time)) or "",
                kind = kind,
                from = unset(row.old_value),
                to = unset(row.new_value),
                actor = actor or user,
                token = token,
            }
        end
    end
    return found, nil
end

function Backend.dwell(self: Backend): ({ core.Dwell }?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local doc
    doc, message = self:__export(detail_of(self).id)
    if not doc then
        return nil, message
    end
    local verify = self:__stages().verify
    local found: { core.Dwell } = {}
    for _, task in ipairs(rows(doc.tasks)) do
        local column_id = shape.text(task.column_id)
        local task_id = shape.text(task.id)
        local discarded = table.find(shape.words(task.labels), core.DISCARDED) ~= nil
        if task_id and self:__column_done(column_id) and not discarded then
            local landed = self:__column_name(column_id)
            local entered, finished
            for _, event in ipairs(rows(task.history)) do
                local stamp = shape.text(present(event.created_at))
                local at = event.kind == "moved" and stamp and box.parse_time(stamp)
                if at and present(event.to) == verify and (not entered or at > entered) then
                    entered = at
                elseif at and present(event.to) == landed and (not finished or at > finished) then
                    finished = at
                end
            end
            if entered and finished and finished >= entered then
                found[#found + 1] = { id = task_id, verify = entered, done = finished }
            end
        end
    end
    return found, nil
end

function Backend.comments(self: Backend, id: string): ({ core.Comment }?, string?)
    local items, message = self:__rows("GET", "/api/tasks/" .. id .. "/comments")
    if not items then
        return nil, message
    end
    local found: { core.Comment } = {}
    for _, comment in ipairs(items) do
        local read = pombcomment.read(comment, self:__question(comment.question))
        if read then
            found[#found + 1] = read
        end
    end
    return found, nil
end

---Copy a comment's question with its answer, recommendation and choice columns resolved.
---@param question the raw question from the comment
---@return the question, nil when the comment holds no question
---@private
function Backend.__question(self: Backend, question: unknown): core.Question?
    local raw = object(present(question))
    if raw == nil then
        return nil
    end
    local choices: { core.QuestionChoice } = {}
    for index, choice in ipairs(rows(raw.choices)) do
        local column_id = shape.text(present(choice.column_id))
        choices[index] = {
            label = shape.text(choice.label) or "",
            column_id = column_id,
            column = if column_id then self:__column_name(column_id) else nil,
        }
    end
    local answered = object(present(raw.answer))
    return {
        text = shape.text(raw.text) or "",
        why = raw.why,
        answer = if answered
            then {
                choice = shape.number(answered.choice),
                other = shape.text(answered.other),
                quote = shape.text(answered.quote),
                answered_by = shape.text(present(answered.answered_by)),
                answered_at = shape.text(present(answered.answered_at)),
            }
            else nil,
        recommended = shape.number(present(raw.recommended)),
        addressee = shape.text(present(raw.addressee)),
        choices = choices,
    }
end

local function refused_comment(message: string?, status: number?, doc: unknown): string?
    if status == FORBIDDEN and shape.field(doc, "code") ~= CARD_LOCKED then
        return core.transport_refusal(core.TransportReason.NOT_YOURS)
    end
    return message
end

function Backend.edit_note(
    self: Backend,
    id: string,
    comment: string,
    body: string
): (boolean?, string?)
    local done, message, status, doc = self:__request(
        "PATCH",
        "/api/tasks/" .. id .. "/comments/" .. comment,
        { body = core.with_agent(body, dev_os.getenv(AGENT_VARIABLE)) }
    )
    if not done then
        return nil, refused_comment(message, status, doc)
    end
    return true, nil
end

function Backend.delete_note(self: Backend, id: string, comment: string): (boolean?, string?)
    local done, message, status, doc =
        self:__request("DELETE", "/api/tasks/" .. id .. "/comments/" .. comment)
    if not done then
        return nil, refused_comment(message, status, doc)
    end
    return true, nil
end

---The palette of a loaded board as a set of `label (value)` entries.
---@param backend a board whose detail and palette are loaded
---@return the entries
local function palette_entries(backend: Backend): { [string]: boolean }
    local entries: { [string]: boolean } = {}
    for id, label in pairs(backend.__colors or {}) do
        entries[label .. " (" .. tostring((backend.__values or {})[id]) .. ")"] = true
    end
    return entries
end

---List the keys of `have` that `want` lacks, sorted.
---@param have the keys to check
---@param want the keys that must hold them
---@return the missing keys
local function lacking(have: { [string]: boolean }, want: { [string]: boolean }): { string }
    local missing: { string } = {}
    for key in pairs(have) do
        if not want[key] then
            missing[#missing + 1] = key
        end
    end
    table.sort(missing)
    return missing
end

---Read the keys of a loaded board's custom fields as a set.
---@param backend a board whose detail is loaded
---@return the keys
---@return why the fields were not read
local function field_key_set(backend: Backend): ({ [string]: boolean }?, string?)
    local fields, message = backend:__fields(detail_of(backend).id)
    if not fields then
        return nil, message
    end
    local keys: { [string]: boolean } = {}
    for _, item in ipairs(fields) do
        local key = shape.text(item.key)
        if key then
            keys[key] = true
        end
    end
    return keys, nil
end

function Backend.move_to_board(
    self: Backend,
    id: string,
    name: string,
    column: string,
    opts: core.MoveOpts?
): (boolean?, string?, core.CrossMoveReason?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message, nil, nil
    end
    local target = self:__board(name)
    ok, message = target:__load()
    if not ok then
        return nil, message, nil, nil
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
        return nil, message, nil, nil
    end
    want, message = field_key_set(target)
    if not want then
        return nil, message, nil, nil
    end
    local absent = lacking(have, want)
    if #absent > 0 then
        return nil, nil, core.CrossMoveReason.FIELDS, table.concat(absent, ", ")
    end
    local column_id = target:__column_id(column)
    if not column_id then
        return nil, nil, core.CrossMoveReason.NO_COLUMN, nil
    end
    if target:__column_done(column_id) and not (opts and opts.closed) then
        return nil, nil, core.CrossMoveReason.DONE, nil
    end
    local moved
    moved, message = self:__request(
        "POST",
        "/api/tasks/" .. id .. "/move",
        { column_id = column_id, position = TOP },
        opts and opts.fence
    )
    if not moved then
        return nil, message, nil, nil
    end
    return true, nil, nil, nil
end

function Backend.move(
    self: Backend,
    id: string,
    column: string,
    opts: core.MoveOpts?
): (boolean?, string?, core.MoveReason?)
    local ok, message = self:__load()
    if not ok then
        return nil, message, nil
    end
    local target = self:__column_id(column)
    if not target then
        return nil, nil, core.MoveReason.NO_COLUMN
    end
    local chosen: core.MoveOpts = opts or {}
    local body: { [string]: unknown } = { column_id = target, position = chosen.position or TOP }
    if chosen.lane then
        local lane_id = self:__lane_id(chosen.lane)
        if not lane_id then
            return nil, nil, core.MoveReason.NO_LANE
        end
        body.swimlane_id = lane_id
    end
    local moved, status, doc
    moved, message, status, doc = self:__request(
        "POST",
        "/api/tasks/" .. id .. "/move" .. (if chosen.force then "?force=true" else ""),
        body,
        chosen.fence
    )
    if not moved then
        if status == CONFLICT and shape.field(doc, "code") == LIMIT_REACHED then
            local said = shape.text(present(shape.field(doc, "message")))
            return nil, said or message, core.MoveReason.FULL
        end
        return nil, message, nil
    end
    return true, nil, nil
end

function Backend.set_size(
    self: Backend,
    id: string,
    color: string,
    fence: number?
): (boolean?, string?)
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
    return true, nil
end

function Backend.set_due(
    self: Backend,
    id: string,
    date: string?,
    fence: number?
): (boolean?, string?)
    local value = date or json.null
    local done, message = self:__request("PATCH", "/api/tasks/" .. id, { due_at = value }, fence)
    if not done then
        return nil, message
    end
    return true, nil
end

function Backend.set_description(
    self: Backend,
    id: string,
    text: string,
    fence: number?
): (boolean?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local done
    done, message = self:__request("PATCH", "/api/tasks/" .. id, { description = text }, fence)
    if not done then
        return nil, message
    end
    return true, nil
end

function Backend.set_name(
    self: Backend,
    id: string,
    name: string,
    fence: number?
): (boolean?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local done
    done, message = self:__request("PATCH", "/api/tasks/" .. id, { name = name }, fence)
    if not done then
        return nil, message
    end
    return true, nil
end

function Backend.set_checks(
    self: Backend,
    id: string,
    runs: { string },
    fence: number?
): (boolean?, string?)
    return self:set_field(id, core.CHECKS_FIELD, table_rows(runs), fence)
end

function Backend.set_field(
    self: Backend,
    id: string,
    key: string,
    value: core.FieldValue,
    fence: number?
): (boolean?, string?)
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
    return true, nil
end

function Backend.set_labels(
    self: Backend,
    id: string,
    labels: { string },
    fence: number?
): (boolean?, string?)
    local ok, message = self:__load()
    if not ok then
        return nil, message
    end
    local done
    done, message = self:__request("PATCH", "/api/tasks/" .. id, { labels = labels }, fence)
    if not done then
        return nil, message
    end
    return true, nil
end

function Backend.make_epic(self: Backend, id: string, fence: number?): (boolean?, string?)
    local made, message =
        self:__request("PATCH", "/api/tasks/" .. id, { kind = core.Kind.EPIC }, fence)
    if not made then
        return nil, message
    end
    return true, nil
end

function Backend.add_outcome(
    self: Backend,
    id: string,
    text: string,
    fence: number?
): (boolean?, string?)
    local made, message =
        self:__request("POST", "/api/tasks/" .. id .. "/subtasks", { name = text }, fence)
    if not made then
        return nil, message
    end
    return true, nil
end

function Backend.set_outcome(
    self: Backend,
    id: string,
    outcome: string,
    fields: core.OutcomeFields,
    fence: number?
): (boolean?, string?)
    local body: Doc = { name = fields.name, done = fields.done }
    local done, message =
        self:__request("PATCH", "/api/tasks/" .. id .. "/subtasks/" .. outcome, body, fence)
    if not done then
        return nil, message
    end
    return true, nil
end

function Backend.delete_outcome(
    self: Backend,
    id: string,
    outcome: string,
    fence: number?
): (boolean?, string?)
    local done, message, status, doc =
        self:__request("DELETE", "/api/tasks/" .. id .. "/subtasks/" .. outcome, nil, fence)
    if not done then
        local needs_lead = status == FORBIDDEN
            and shape.field(doc, "code") == PERMISSION_DENIED
            and shape.field(doc, "permission") == SUBTASKS_DELETE
        if needs_lead then
            return nil, core.transport_refusal(core.TransportReason.NEEDS_LEAD)
        end
        return nil, message
    end
    return true, nil
end

---Call `__request` again after a short nap while Pomb answers 503 `busy`.
---@private
---@param method the HTTP method
---@param path the path under the server's URL
---@param file a file to send as the multipart body
---@param save a file to write the answer body to
---@param bytes raw bytes to send as the body
---@return the decoded answer
---@return why the call failed
---@return the HTTP status when pomb refused the call
---@return the decoded body of a refused call
function Backend.__patient(
    self: Backend,
    method: string,
    path: string,
    file: string?,
    save: string?,
    bytes: string?
): (unknown?, string?, number?, unknown?)
    local busy_code = "busy"
    local busy_status = 503
    local busy_tries = 3
    local busy_nap_seconds = 2
    local upload_seconds = 600
    local doc, message, status, answer
    if method == "GET" then
        busy_tries = 1
    end
    for tries = 1, busy_tries do
        doc, message, status, answer =
            self:__request(method, path, bytes, nil, upload_seconds, file, save)
        local busy = status == busy_status and shape.field(answer, "code") == busy_code
        if doc or not busy or tries == busy_tries then
            break
        end
        dev_os.nap(busy_nap_seconds)
    end
    return doc, message, status, answer
end

function Backend.attachments(self: Backend, id: string): ({ core.Attachment }?, string?)
    local reply, message = self:__patient("GET", "/api/tasks/" .. id .. "/attachments")
    if not reply then
        return nil, message
    end
    local found: { core.Attachment } = {}
    for _, row in ipairs(rows(reply)) do
        local attachment_id, name = shape.text(row.id), shape.text(row.name)
        local size = shape.number(row.size)
        if attachment_id and name and size then
            found[#found + 1] = { id = attachment_id, name = name, size = size }
        end
    end
    return found, nil
end

function Backend.download(
    self: Backend,
    id: string,
    attachment: string,
    path: string
): (boolean?, string?)
    local done, message = self:__patient(
        "GET",
        "/api/tasks/" .. id .. "/attachments/" .. attachment .. "/file",
        nil,
        path
    )
    if not done then
        return nil, message
    end
    return true, nil
end

function Backend.attach(self: Backend, id: string, path: string): (core.Attachment?, string?)
    local doc, message = self:__patient("POST", "/api/tasks/" .. id .. "/attachments", path)
    if not doc then
        return nil, message
    end
    local result = object(shape.items(shape.field(doc, "results"))[1])
    if result == nil then
        return nil, core.transport_refusal(core.TransportReason.UNREADABLE)
    end
    local refusal = object(result.error)
    if refusal then
        local why = shape.text(present(refusal.message)) or shape.text(present(refusal.code))
        return nil, why or "Pomb refused it."
    end
    local made = object(result.attachment)
    if made == nil then
        return nil, core.transport_refusal(core.TransportReason.UNREADABLE)
    end
    local attachment_id, name = shape.text(made.id), shape.text(made.name)
    local size = shape.number(made.size)
    if attachment_id == nil or name == nil or size == nil then
        return nil, core.transport_refusal(core.TransportReason.UNREADABLE)
    end
    return { id = attachment_id, name = name, size = size }, nil
end

function Backend.replace(
    self: Backend,
    id: string,
    attachment: string,
    path: string
): (core.Attachment?, string?)
    local bytes, why = fs.read(path)
    if not bytes then
        return nil, why
    end
    local doc, message, status, answer =
        self:__patient("PUT", `/api/tasks/{id}/attachments/{attachment}/file`, nil, nil, bytes)
    if not doc then
        local needs_admin = status == FORBIDDEN
            and shape.field(answer, "code") == PERMISSION_DENIED
            and shape.field(answer, "permission") == ATTACHMENTS_REPLACE
        if needs_admin then
            return nil, NEEDS_ADMIN_REPLACE
        end
        return nil, message
    end
    local made = object(doc)
    if made == nil then
        return nil, core.transport_refusal(core.TransportReason.UNREADABLE)
    end
    local attachment_id, name = shape.text(made.id), shape.text(made.name)
    local size = shape.number(made.size)
    if attachment_id == nil or name == nil or size == nil then
        return nil, core.transport_refusal(core.TransportReason.UNREADABLE)
    end
    return { id = attachment_id, name = name, size = size }, nil
end

function Backend.detach(self: Backend, id: string, attachment: string): (boolean?, string?)
    local done, message =
        self:__patient("DELETE", "/api/tasks/" .. id .. "/attachments/" .. attachment)
    if not done then
        return nil, message
    end
    return true, nil
end

function Backend.questions(self: Backend): ({ core.OpenQuestion }?, string?)
    local reply, message = self:__patient("GET", "/api/questions/open")
    if not reply then
        return nil, message
    end
    local found: { core.OpenQuestion } = {}
    for _, row in ipairs(rows(reply)) do
        local card, title = shape.text(row.task_id), shape.text(row.task_name)
        local board, column = shape.text(row.board_name), shape.text(row.column_name)
        local comment, text = shape.text(row.comment_id), shape.text(row.question)
        local asker, seconds = shape.text(row.asker), shape.number(row.age_seconds)
        if card and title and board and column and comment and text and asker and seconds then
            found[#found + 1] = {
                card = card,
                title = title,
                board = board,
                column = column,
                comment = comment,
                text = text,
                asker = asker,
                seconds = seconds,
            }
        end
    end
    return found, nil
end

function Backend.link(self: Backend, id: string, kind: string, other: string): (boolean?, string?)
    local made, message =
        self:__request("POST", "/api/tasks/" .. id .. "/links", { kind = kind, target_id = other })
    if not made then
        return nil, message
    end
    return true, nil
end

function Backend.links(self: Backend, id: string): ({ core.Link }?, string?)
    local own, message = self:__board_id()
    if not own then
        return nil, message
    end
    local fetched
    fetched, message = self:__rows("GET", "/api/tasks/" .. id .. "/links")
    if not fetched then
        return nil, message
    end
    local names: { [string]: string } = {}
    local named = false
    local found: { core.Link } = {}
    for _, link in ipairs(fetched) do
        local kind, target = shape.text(link.kind), shape.text(link.target_id)
        if kind == nil or target == nil then
            continue
        end
        local home = shape.text(present(link.board_id))
        local name: string?
        if home and home ~= own then
            if not named then
                local boards
                boards, message = self:__rows("GET", "/api/boards")
                if not boards then
                    return nil, message
                end
                for _, entry in ipairs(boards) do
                    local entry_id, entry_name = shape.text(entry.id), shape.text(entry.name)
                    if entry_id and entry_name then
                        names[entry_id] = entry_name
                    end
                end
                named = true
            end
            name = names[home] or home
        end
        found[#found + 1] = { kind = kind, id = target, board = name }
    end
    return found, nil
end

---Remove the link of one kind from `source` to `target`, as the source's own tasks list it.
---@return whether a link was deleted, false when the source has none
---@return why Pomb refused
function Backend.__drop_link(
    self: Backend,
    source: string,
    kind: string,
    target: string
): (boolean?, string?)
    local fetched, message = self:__rows("GET", "/api/tasks/" .. source .. "/links")
    if not fetched then
        return nil, message
    end
    for _, link in ipairs(fetched) do
        local link_id = shape.text(link.id)
        if link.kind == kind and link.target_id == target and link_id then
            local gone, status, doc
            gone, message, status, doc =
                self:__request("DELETE", "/api/tasks/" .. source .. "/links/" .. link_id)
            if gone then
                return true, nil
            end
            if
                status == FORBIDDEN
                and shape.field(doc, "permission") == LINKS_DELETE
                and present(shape.field(doc, "board_id")) == nil
            then
                return nil,
                    "Pomb kept the link: this token can delete only the links it created, and this one"
                        .. " was made by another token or before Pomb 0.5.40."
            end
            return nil, message
        end
    end
    return false, nil
end

function Backend.unlink(self: Backend, id: string, kind: string, other: string): (boolean?, string?)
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
    return true, nil
end

function Backend.family(self: Backend, id: string): (core.Family?, string?)
    local task, message = self:__object("GET", "/api/tasks/" .. id)
    if not task then
        return nil, message
    end
    local parent: { id: string, name: string }?
    local owner = object(task.parent)
    local owner_id = if owner then shape.text(owner.id) else nil
    if owner and owner_id then
        parent = { id = owner_id, name = tostring(owner.name) }
    end
    local family: core.Family = { parent = parent, epic = epic_counts(task) ~= nil }
    local total = shape.number(task.children_total)
    if total and total > 0 then
        local children: core.Children =
            { done = shape.number(task.children_done) or 0, total = total }
        family.children = children
        local kids = rows(task.children)
        if #kids > 0 then
            local items: { core.Child } = {}
            local own = self:__board_id()
            local names: { [string]: unknown } = {}
            local named = false
            for _, child in ipairs(kids) do
                local home = shape.text(present(child.board_id))
                local home_name
                if home and own and home ~= own then
                    if not named then
                        for _, entry in ipairs(self:__rows("GET", "/api/boards") or {}) do
                            local entry_id = shape.text(entry.id)
                            if entry_id then
                                names[entry_id] = entry.name
                            end
                        end
                        named = true
                    end
                    home_name = shape.text(present(names[home]))
                end
                items[#items + 1] = {
                    id = tostring(child.id),
                    name = tostring(child.name),
                    board = home_name,
                    column = shape.text(present(child.column_name)),
                    done = child.done == true,
                }
            end
            children.items = items
        end
    end
    return family, nil
end

function Backend.needs_human(self: Backend): ({ core.HumanCard }?, ({ string } | string)?)
    return inbox.list({
        object = function(path: string): (Doc?, string?)
            local doc, message = self:__object("GET", path)
            return doc, message
        end,
        rows = function(path: string): { Doc }?
            local found = self:__rows("GET", path)
            return found
        end,
        comments = function(id: string): { core.Comment }?
            local found = self:comments(id)
            return found
        end,
        url = function(id: string): string
            return self:card_url(id)
        end,
    })
end

function Backend.boards(self: Backend): ({ string }?, string?)
    local found, message = self:__rows("GET", "/api/boards")
    if not found then
        return nil, message
    end
    local names: { string } = {}
    for _, entry in ipairs(found) do
        local name = shape.text(entry.name)
        if name then
            names[#names + 1] = name
        end
    end
    return names, nil
end

function Backend.columns(self: Backend, name: string?): ({ core.ColumnRow }?, string?)
    local home = self
    if name and name ~= self.__opts.name then
        home = self:__board(name)
    end
    local id, message = home:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = home:__object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local found: { core.ColumnRow } = {}
    for _, column in ipairs(rows(detail.columns)) do
        local column_name = shape.text(column.name)
        if column_name == nil then
            continue
        end
        local stage = shape.text(column.stage)
        found[#found + 1] = {
            name = column_name,
            is_done = column.is_done == true,
            clears_blockers = column.clears_blockers == true,
            gate_pending = column.gate_pending == true,
            is_blocked = column.is_blocked == true,
            stage = if stage ~= "" then stage else nil,
            wip_limit = shape.number(column.wip_limit),
            outcomes_locked = if type(column.outcomes_locked) == "boolean"
                then column.outcomes_locked
                else nil,
        }
    end
    return found, nil
end

local function limit_mode_of(detail: Doc): string
    if detail.limit_mode == core.LimitMode.REFUSE then
        return core.LimitMode.REFUSE
    end
    return core.LimitMode.WARN
end

function Backend.limits(self: Backend, name: string?): (core.Limits?, string?)
    -- Limits change on Pomb at any time, so each call reads the board fresh
    local home = self
    if name and name ~= self.__opts.name then
        home = self:__board(name)
    end
    local id, message = home:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = home:__object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end

    -- Pomb names columns by id, so keep each column's name and board position to read the groups
    local found_limits: core.Limits = { columns = {}, units = {}, groups = {} }
    local names: { [string]: string } = {}
    local order: { [string]: number } = {}
    for index, column in ipairs(rows(detail.columns)) do
        local column_id, column_name = shape.text(column.id), shape.text(column.name)
        if column_id == nil or column_name == nil then
            continue
        end
        names[column_id] = column_name
        order[column_id] = index
        local wip_limit = shape.number(column.wip_limit)
        if wip_limit then
            found_limits.columns[column_name] = wip_limit
            found_limits.units[column_name] = shape.text(column.limit_unit) or limits.COUNT
        end
    end

    -- A group lists column ids in any order, and dev reports them by name in board order
    for _, group in ipairs(rows(detail.limit_groups)) do
        local ids: { string } = {}
        for _, column_id in ipairs(shape.words(group.column_ids)) do
            if names[column_id] then
                ids[#ids + 1] = column_id
            end
        end
        table.sort(ids, function(a: string, b: string): boolean
            return order[a] < order[b]
        end)
        local columns: { string } = {}
        for _, column_id in ipairs(ids) do
            columns[#columns + 1] = names[column_id]
        end
        local group_limit = shape.number(group.limit)
        if #columns > 0 and group_limit then
            found_limits.groups[#found_limits.groups + 1] = {
                columns = columns,
                limit = group_limit,
                count = shape.number(group.count),
            }
        end
    end
    found_limits.mode = limit_mode_of(detail)
    return found_limits, nil
end

function Backend.limit_groups(self: Backend): ({ core.LimitGroupRow }?, string?)
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = self:__object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local groups: { core.LimitGroupRow } = {}
    for _, group in ipairs(rows(detail.limit_groups)) do
        local group_id, group_limit = shape.text(group.id), shape.number(group.limit)
        if group_id and group_limit then
            groups[#groups + 1] = {
                id = group_id,
                column_ids = shape.words(group.column_ids),
                limit = group_limit,
            }
        end
    end
    return groups, nil
end

function Backend.limit_mode(self: Backend): (string?, string?)
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = self:__object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    return limit_mode_of(detail), nil
end

function Backend.set_limit_mode(self: Backend, mode: string): (boolean?, string?)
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
    return true, nil
end

---Find the ids of the columns a limit group names, matched without case.
---@param detail the board
---@param names the column names
---@return the ids in the order of the names, nil when the board lacks a column
local function ids_named(detail: Doc, names: { string }): { string }?
    local ids: { string } = {}
    for _, wanted in ipairs(names) do
        for _, column in ipairs(rows(detail.columns)) do
            local column_id, column_name = shape.text(column.id), shape.text(column.name)
            if column_id and column_name and column_name:lower() == wanted:lower() then
                ids[#ids + 1] = column_id
                break
            end
        end
    end
    if #ids ~= #names then
        return nil
    end
    return ids
end

function Backend.add_limit_group(
    self: Backend,
    names: { string },
    limit: number
): (boolean?, string?)
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = self:__object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local ids = ids_named(detail, names)
    if not ids then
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
    return true, nil
end

function Backend.set_limit_group(
    self: Backend,
    names: { string },
    limit: number
): (boolean?, string?)
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = self:__object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local wanted = ids_named(detail, names)
    if not wanted then
        return nil, "The board lacks a column of " .. table.concat(names, ", ") .. "."
    end
    for _, group in ipairs(rows(detail.limit_groups)) do
        local held: { [string]: boolean } = {}
        for _, column_id in ipairs(shape.words(group.column_ids)) do
            held[column_id] = true
        end
        local covers = true
        for _, column_id in ipairs(wanted) do
            covers = covers and held[column_id] == true
        end
        local group_id = shape.text(group.id)
        if covers and group_id then
            local done
            done, message = self:__request(
                "PATCH",
                "/api/boards/" .. id .. "/limit-groups/" .. group_id,
                { column_ids = group.column_ids, limit = limit }
            )
            if not done then
                return nil, message
            end
            return true, nil
        end
    end
    return nil, "The board has no limit group that holds " .. table.concat(names, ", ") .. "."
end

function Backend.narrow_limit_group(
    self: Backend,
    group_id: string,
    names: { string },
    limit: number
): (boolean?, string?)
    -- Read the board to find the ids of the columns named
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = self:__object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local ids = ids_named(detail, names)
    if not ids then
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
    return true, nil
end

---Build the backend of another board on the same server, which shares this one's token and
---failure record.
---@private
---@param name the other board's name
---@return the other board's backend
function Backend.__board(self: Backend, name: string): Backend
    local mine = self.__opts
    local opts: Opts = {
        url = mine.url,
        token = mine.token,
        name = name,
        lead = mine.lead,
        standing = mine.standing,
        setting = mine.setting,
    }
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

function Backend.other_board(self: Backend, name: string): (core.Backend?, string?)
    return self:__board(name), nil
end

local function escaped(word: string): string
    return (
        word:gsub("[^%w%-%._~,]", function(char: string): string
            return string.format("%%%02X", char:byte())
        end)
    )
end

function Backend.wait(
    self: Backend,
    after: string?,
    kinds: { string }?,
    timeout: number?
): (core.Events?, string?, string?, boolean?)
    self.__exports = nil
    local loaded, message = self:__load()
    if not loaded then
        return nil, message, nil, nil
    end
    local seconds = timeout or WAIT_SECONDS
    local query: { string } = { "timeout=" .. string.format("%d", seconds) }
    if after then
        query[#query + 1] = "after=" .. escaped(after)
    end
    if kinds and #kinds > 0 then
        query[#query + 1] = "kinds=" .. escaped(table.concat(kinds, ","))
    end
    local reply, status, answer
    reply, message, status, answer = self:__request(
        "GET",
        "/api/boards/" .. detail_of(self).id .. "/events/wait?" .. table.concat(query, "&"),
        nil,
        nil,
        seconds + WAIT_MARGIN_SECONDS
    )
    if not reply then
        if status == GONE and shape.field(answer, "code") == CURSOR_EXPIRED then
            return nil, message, shape.text(present(shape.field(answer, "oldest_cursor"))), nil
        end
        if status == TOO_MANY_REQUESTS and shape.field(answer, "code") == TOO_MANY_WAITS then
            return nil, message, nil, true
        end
        return nil, message, nil, nil
    end
    local doc = object(reply)
    local cursor = if doc then shape.text(doc.cursor) else nil
    if doc == nil or cursor == nil then
        return nil, self:__refuse(core.TransportReason.UNREADABLE), nil, nil
    end
    local events: { core.Event } = {}
    for _, event in ipairs(rows(doc.events)) do
        local kind, task_id = shape.text(event.kind), shape.text(event.task_id)
        if kind == nil or task_id == nil then
            continue
        end
        local column = shape.text(present(event.column_id))
        local from = shape.text(present(event.from_column_id))
        local function known(id: string?): string?
            local name = if id then self:__column_name(id) else nil
            return if name ~= "?" then name else nil
        end
        local actor_kind = shape.text(event.actor_kind)
        local stamp = shape.text(event.at)
        events[#events + 1] = {
            kind = kind,
            task_id = task_id,
            column = known(column),
            from_column = known(from),
            actor = if actor_kind then ACTORS[actor_kind] else nil,
            at = if stamp then box.parse_time(stamp) else nil,
        }
    end
    return { cursor = cursor, events = events }, nil, nil, nil
end

function Backend.claim(
    self: Backend,
    id: string,
    claimant: string,
    opts: core.ClaimOpts
): (number?, string?)
    local path = "/api/tasks/" .. id .. "/owner"
    local owner, message, status
    local unfinished = core.open_children(opts.epic)
    if unfinished > 0 and opts.epic then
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
    local taken = shape.number(present(shape.field(owner, "fence")))
    if taken == nil then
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
    return taken, nil
end

function Backend.release(
    self: Backend,
    id: string,
    fence: number,
    expected: string?
): (boolean?, string?, core.ReleaseReason?, string?)
    local task, message = self:__object("GET", "/api/tasks/" .. id)
    if not task then
        return nil, message, nil, nil
    end
    local name = holder(task)
    if not name then
        return true, nil, nil, nil
    end
    if expected and name ~= expected then
        return nil,
            "Card "
                .. id
                .. " is held by "
                .. name
                .. " now, not by "
                .. expected
                .. ". Nothing was released.",
            nil,
            nil
    end
    local owner = object(task.owner)
    if owner and shape.field(owner.holder, "kind") == core.ACTOR.HUMAN then
        return nil, nil, core.ReleaseReason.HELD_BY_MEMBER, name
    end
    local claim = object(task.claim)
    local done
    done, message = self:__request(
        "POST",
        "/api/tasks/" .. id .. "/owner/release",
        { name = name },
        fence
            or shape.number(present(owner and owner.fence))
            or shape.number(present(claim and claim.fence))
    )
    if not done then
        return nil, message, nil, nil
    end
    return true, nil, nil, nil
end

function Backend.keepalive(
    self: Backend,
    id: string,
    fence: number,
    ticks: number,
    state: string,
    name: string
): (number?, string?)
    local reference = self.__opts.token
    if not reference or not (entry_of(reference) or secretref.of(reference)) then
        return nil, BAD_REF:format(self.__opts.setting or "token")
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
        reference,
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
    return proc.pid, nil
end

---Join names with commas for a message.
---@param names the names
---@return the names, or `none` for an empty list
local function join_names(names: { string }): string
    return if #names > 0 then table.concat(names, ", ") else "none"
end

export type MintOpts = core.MintOpts

---Find an agent role's id by its name.
---@private
---@param role the agent role's name
---@return the id
---@return why there is none, which names the roles Pomb has
function Backend.__role_id(self: Backend, role: string): (string?, string?)
    local roles, message = self:__rows("GET", ROLES_LIST_PATH)
    if not roles then
        return nil, message
    end
    local id: string?
    local names: { string } = {}
    for _, row in ipairs(roles) do
        names[#names + 1] = shape.text(present(row.name)) or "?"
        if row.name == role then
            id = shape.text(present(row.id))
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
    return id, nil
end

---Wrap the backend's calls for the role module, which keeps their types out of this module.
---@return the calls pombroles needs
function Backend.__roles_transport(self: Backend): pombroles.Transport
    return {
        request = function(
            method: string,
            path: string,
            body: (Doc | string)?,
            form: boolean?
        ): pombroles.Answer
            local reply, message, status, refused =
                self:__request(method, path, body, nil, nil, nil, nil, form)
            return { reply = reply, message = message, status = status, refused = refused }
        end,
        rows = function(path: string): ({ Doc }?, string?)
            return self:__rows("GET", path)
        end,
        role_id = function(role: string): (string?, string?)
            return self:__role_id(role)
        end,
    }
end

---Make an agent role.
---@param name the role's name
---@param permissions the permission names of its template
---@return the role's id and name
---@return why nothing was made
function Backend.add_role(
    self: Backend,
    name: string,
    permissions: { string }
): ({ id: string, name: string }?, string?)
    return pombroles.add(self:__roles_transport(), name, permissions)
end

---Grant an agent role on boards, finding the role and every board by name before the first write.
---@param role the role's name
---@param boards the boards' names
---@param granted called with a board's name once its grant is made
---@return true once every board is granted
---@return why a grant was not made
function Backend.grant_role(
    self: Backend,
    role: string,
    boards: { string },
    granted: (board: string) -> ()
): (boolean?, string?)
    return pombroles.grant(self:__roles_transport(), role, boards, granted)
end

---Approve a device pairing as an agent role.
---@param code the user code the device shows
---@param role the role's name
---@return true once Pomb approved the pairing
---@return why it did not
function Backend.approve_device(self: Backend, code: string, role: string): (boolean?, string?)
    return pombroles.approve(self:__roles_transport(), code, role)
end

---Issue a role token as a child of the token in use and keep it in the file of
---`name`, deleting the expired token files on the way.
---
---The token goes to the file and nowhere else.
---@param role the agent role's name
---@param name the agent name to issue as, the `DEV_AGENT` of the runner
---@param opts the lifetime and whether to renew a live token
---@return what was issued, without the token
---@return why nothing was issued
function Backend.mint(
    self: Backend,
    role: string,
    name: string,
    opts: MintOpts?
): ({ role: string, label: string, expires: number }?, string?)
    local chosen: MintOpts = opts or {}
    local hours = chosen.hours
    local id, message = self:__role_id(role)
    if not id then
        return nil, message
    end
    local deleted = false
    if chosen.renew then
        local dropped, why = self:__drop_child(name)
        if dropped == nil then
            return nil, why
        end
        deleted = dropped
    end
    local reply, status, doc
    self.__rate = MINT_BUDGET
    reply, message, status, doc = self:__request(
        "POST",
        CHILDREN_PATH,
        { name = name, role_id = id, expires_in_hours = hours or M.MAX_TOKEN_HOURS }
    )
    self.__rate = nil
    local code = shape.field(doc, "code")
    local refusal = shape.text(present(shape.field(doc, "message"))) or ""
    local limit = refusal:match("(%d+) hours at most")
    local failed
    if status == HTTP_ERROR and limit and chosen.file then
        failed = "Pomb refused the agent key. It asked for "
            .. (hours or M.MAX_TOKEN_HOURS)
            .. " hours, and the issuer allows "
            .. limit
            .. " hours at most. The owner raises child_lifetime_hours of the lead token in the browser."
    elseif status == HTTP_ERROR and limit then
        failed = "Pomb refused the lifetime. The owner allows "
            .. limit
            .. " hours at most. Pass a lower --hours."
    elseif status == CONFLICT and chosen.file then
        failed = "Another agent key already has the name " .. name .. "."
    elseif status == CONFLICT then
        failed = "Another token already has the name "
            .. name
            .. ". Pick another --as or wait for that token to expire."
    elseif status == TOO_MANY_REQUESTS then
        failed = "Pomb's mint limit held through every wait dev allowed. Pomb lets an issuer"
            .. " mint 20 tokens and then one every 2 seconds. Try again in a minute."
    elseif status == HTTP_ERROR and code == UNKNOWN_ROLE then
        failed = "Pomb has no agent role named " .. role .. "."
    elseif status == FORBIDDEN and code == EXCEEDS_GRANT then
        failed = "The token in use cannot issue the "
            .. role
            .. " role: it asks for more than this token holds or the role is granted on a board this token lacks ("
            .. (shape.text(present(shape.field(doc, "message"))) or "no message")
            .. ")."
    elseif not reply then
        failed = message
    end
    if failed then
        local said = failed :: string
        if deleted then
            said = said .. " The old token was already deleted, so mint again without --renew."
        end
        return nil, said
    end
    local raw = shape.text(present(shape.field(reply, "raw_token")))
    if not raw or not raw:find(TOKEN_PATTERN) then
        return nil, core.transport_refusal(core.TransportReason.NO_TOKEN)
    end
    local expires = tonumber(shape.field(reply, "expires_at")) or 0
    tokenfile.sweep(os.time())
    local ok
    local reason, detail
    ok, message, reason, detail =
        tokenfile.write(chosen.file or name, raw, expires, if chosen.file then nil else role)
    if not ok then
        return self:__undo_mint(name, core.file_refusal(reason, message, detail))
    end
    return {
        role = shape.text(present(shape.field(reply, "role_name"))) or role,
        label = shape.text(present(shape.field(reply, "label"))) or "none",
        expires = expires,
    },
        nil
end

---Revoke the token that `mint` issued as `name` after its file could not be written.
---@param name the agent name the token was issued as
---@param kept the refusal that says why the file was not written
---@return the refusal and what became of the issued token
---@private
function Backend.__undo_mint(self: Backend, name: string, kept: string): (nil, string)
    local undone, why, gone = self:revoke(name)
    if gone then
        return nil, kept .. " " .. (why or "")
    end
    if not undone then
        return nil, kept .. " The token stays issued. " .. (why or "")
    end
    if not undone.revoked then
        return nil, kept .. " Pomb listed no token to revoke."
    end
    return nil, kept .. " The token was revoked."
end

---Delete the child token of the token in use that was issued as `name` on
---Pomb, and leave its file alone.
---@param name the agent name the token was issued as
---@return whether a token was deleted, false when none was left
---@return why it failed
---@private
function Backend.__drop_child(self: Backend, name: string): (boolean?, string?)
    local children, message = self:__rows("GET", CHILDREN_PATH)
    if not children then
        return nil, message
    end
    local id: string?
    for _, row in ipairs(children) do
        if row.name == name then
            id = shape.text(present(row.id))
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
    return revoked, nil
end

---Revoke the child token of the token in use that was issued as `name`, and
---delete the file of `name`.
---
---A name that no live child holds, or a token Pomb no longer knows, leaves
---nothing to revoke, and the file goes all the same. Pomb refusing the revoke
---keeps the file.
---@param name the agent name the token was issued as
---@return whether a token was revoked, false when none was left
---@return why it failed
---@return whether Pomb holds no token of `name` any more and only the file delete failed
function Backend.revoke(self: Backend, name: string): ({ revoked: boolean }?, string?, boolean?)
    local revoked, message = self:__drop_child(name)
    if revoked == nil then
        return nil, message, nil
    end
    local ok
    local reason, detail
    ok, message, reason, detail = tokenfile.remove(name)
    if not ok then
        local lead = if revoked then "Revoked the token. " else "Pomb listed no token to revoke. "
        return nil, lead .. core.file_refusal(reason, message, detail), true
    end
    return { revoked = revoked }, nil, nil
end

---Use a token already in hand instead of reading one from its reference.
---@param secret the token, held in memory only
function Backend.authorize(self: Backend, secret: string)
    self.__secret = secret
end

---Check that the token in use is an admin token, on either server shape.
---
---A server that reports a `scope` is admin when it says so. A server that
---reports `permissions` and `boards` is admin when the token holds every
---permission the catalog lists for the admin preset and is assigned all boards.
---@return whether the token is admin
---@return why not, or why it could not be read
function Backend.admin(self: Backend): (boolean?, string?)
    local who, message = self:__object("GET", WHOAMI_PATH)
    if not who then
        return nil, message
    end
    if type(who.permissions) ~= "table" then
        local scope = shape.text(present(who.scope)) or "none"
        if scope ~= ADMIN then
            return nil, "The approved token has the " .. scope .. " scope, init needs admin."
        end
        return true, nil
    end
    local catalog
    catalog, message = self:__rows("GET", PERMISSIONS_PATH)
    if not catalog then
        return nil, message
    end
    local held: { [string]: boolean } = {}
    for _, name in ipairs(shape.words(who.permissions)) do
        held[name] = true
    end
    local missing: { string } = {}
    local wanted = 0
    for _, entry in ipairs(catalog) do
        local entry_name = shape.text(present(entry.name))
        if entry_name and listed(shape.words(entry.presets), ADMIN) then
            wanted = wanted + 1
            if not held[entry_name] then
                missing[#missing + 1] = entry_name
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
    return true, nil
end

---Say why the board is not in the list the token sees.
---
---A server that reports the token's boards may be hiding the board by
---assignment, which looks the same as a board that does not exist.
---@private
---@return the reason
function Backend.__missing(self: Backend): string
    local name = self.__opts.name
    local who = self:__object("GET", WHOAMI_PATH)
    if who and type(who.boards) == "table" then
        local names: { string } = {}
        for _, entry in ipairs(rows(who.boards)) do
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
---@return the board's id
---@return why it cannot be found
function Backend.__board_id(self: Backend): (string?, string?)
    if self.__id then
        return self.__id, nil
    end
    local boards, message = self:__rows("GET", "/api/boards")
    if not boards then
        return nil, message
    end
    for _, entry in ipairs(boards) do
        local entry_id = shape.text(entry.id)
        if entry.name == self.__opts.name and entry_id then
            self.__id = entry_id
            return entry_id, nil
        end
    end
    return nil, self:__missing()
end

function Backend.find(self: Backend): (boolean?, string?)
    local boards, message = self:__rows("GET", "/api/boards")
    if not boards then
        return nil, message
    end
    for _, entry in ipairs(boards) do
        local entry_id = shape.text(entry.id)
        if entry.name == self.__opts.name and entry_id then
            self.__id = entry_id
            return true, nil
        end
    end
    return false, nil
end

function Backend.create(self: Backend): (boolean?, string?)
    local templates, message = self:__rows("GET", "/api/templates")
    if not templates then
        return nil, message
    end
    local body: { [string]: unknown } = { name = self.__opts.name }
    local used: string?
    for _, template in ipairs(templates) do
        if template.name == TEMPLATE then
            body.template_id = template.id
            used = shape.text(template.name)
        end
    end
    local made
    made, message = self:__object("POST", "/api/boards", body)
    if not made then
        return nil, message
    end
    self.__id = shape.text(made.id)
    self.__detail = nil
    self.__field_keys = nil
    return true, used
end

function Backend.read(self: Backend): (core.LayoutState?, string?)
    local id, message = self:__board_id()
    if not id then
        return nil, message
    end
    local detail
    detail, message = self:__object("GET", "/api/boards/" .. id)
    if not detail then
        return nil, message
    end
    local palette
    palette, message = self:__rows("GET", "/api/boards/" .. id .. "/colors")
    if not palette then
        return nil, message
    end
    local tasks
    tasks, message = self:__summaries(id, nil)
    if not tasks then
        return nil, message
    end
    local fields
    fields, message = self:__fields(id)
    if not fields then
        return nil, message
    end
    local has_checks = false
    local card_fields: { [string]: boolean } = {}
    for _, item in ipairs(fields) do
        has_checks = has_checks or item.key == core.field_key(core.CHECKS_FIELD)
        for name in pairs(CARD_FIELDS) do
            if item.key == core.field_key(name) then
                card_fields[name] = true
            end
        end
    end
    local columns: { core.LayoutColumn } = {}
    local colors: { core.LayoutColor } = {}
    local cards: { { id: string, name: string, color_id: string? } } = {}
    for _, column in ipairs(rows(detail.columns)) do
        local column_id, column_name = shape.text(column.id), shape.text(column.name)
        if column_id == nil or column_name == nil then
            continue
        end
        local stage = shape.text(column.stage)
        columns[#columns + 1] = {
            id = column_id,
            name = column_name,
            is_done = column.is_done == true,
            is_blocked = if type(column.is_blocked) == "boolean" then column.is_blocked else nil,
            stage = if stage ~= "" then stage else nil,
            outcomes_locked = if type(column.outcomes_locked) == "boolean"
                then column.outcomes_locked
                else nil,
        }
    end
    for _, color in ipairs(palette) do
        local color_id, value = shape.text(color.id), shape.text(color.value)
        local label = shape.text(color.label)
        if color_id and value and label then
            colors[#colors + 1] = {
                id = color_id,
                value = value,
                label = label,
                description = shape.text(color.description) or "",
                is_default = color.is_default == true,
                enabled = color.enabled ~= false,
            }
        end
    end
    for _, task in ipairs(tasks) do
        local task_id, task_name = shape.text(task.id), shape.text(task.name)
        if task_id and task_name then
            cards[#cards + 1] = {
                id = task_id,
                name = task_name,
                color_id = shape.text(present(task.color_id)),
            }
        end
    end
    local lanes: { string } = {}
    for _, lane in ipairs(rows(detail.swimlanes)) do
        local lane_name = shape.text(lane.name)
        if lane_name then
            lanes[#lanes + 1] = lane_name
        end
    end
    return {
        columns = columns,
        colors = colors,
        cards = cards,
        has_checks = has_checks,
        card_fields = card_fields,
        lanes = lanes,
    },
        nil
end

function Backend.add_lane(self: Backend, name: string): (boolean?, string?)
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
    return true, nil
end

function Backend.add_checks_field(self: Backend): (boolean?, string?)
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
    return true, nil
end

function Backend.add_card_field(self: Backend, name: string): (boolean?, string?)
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
    return true, nil
end

function Backend.__label_settings(self: Backend): (Doc?, string?, string?)
    local id, message = self:__board_id()
    if not id then
        return nil, message, nil
    end
    local path = "/api/boards/" .. id .. "/label-settings"
    local current
    current, message = self:__object("GET", path)
    if not current then
        return nil, message or "Pomb sent label settings that dev cannot read.", nil
    end
    return current, nil, path
end

local function held_labels(current: Doc): { [string]: boolean }
    local held: { [string]: boolean } = {}
    for _, highlight in ipairs(rows(current.highlights)) do
        local label = shape.text(highlight.label)
        if label then
            held[label] = true
        end
    end
    return held
end

function Backend.highlights(self: Backend): ({ [string]: boolean }?, string?)
    local current, message = self:__label_settings()
    if not current then
        return nil, message
    end
    return held_labels(current), nil
end

function Backend.add_highlights(
    self: Backend,
    wanted: { core.Highlight }
): ({ string } | false | nil, string?)
    local current, message, path = self:__label_settings()
    if not current or not path then
        return nil, message
    end
    local highlights: { Doc } = rows(current.highlights)
    local held = held_labels(current)
    local added: { string } = {}
    for _, highlight in ipairs(wanted) do
        if not held[highlight.label] then
            highlights[#highlights + 1] = { label = highlight.label, color = highlight.color }
            added[#added + 1] = highlight.label
        end
    end
    if #added == 0 then
        return added, nil
    end
    local put
    put, message = self:__request("PUT", path, {
        highlights = highlights,
        show_all = current.show_all == true,
        added = if type(current.added) == "table" then current.added else {},
    })
    if not put then
        return nil, message
    end
    return added, nil
end

function Backend.roles_held(self: Backend): ({ [string]: boolean }?, string?)
    local board_id, message = self:__board_id()
    if not board_id then
        return nil, message
    end
    local reply
    reply, message = self:__request("GET", ROLES_LIST_PATH)
    if type(reply) ~= "table" then
        return nil, message or "Pomb sent a roles list dev cannot read."
    end
    local held: { [string]: boolean } = {}
    for _, row in ipairs(rows(reply)) do
        local standard = shape.text(row.standard)
        for _, id in ipairs(shape.items(row.boards)) do
            if id == board_id and standard then
                held[standard] = true
            end
        end
    end
    return held, nil
end

function Backend.__roles_granted(self: Backend): (boolean, string?)
    local held, message = self:roles_held()
    if not held then
        return false, message
    end
    for _, key in ipairs(M.STANDARD_ROLE_KEYS) do
        if not held[key] then
            return false, nil
        end
    end
    return true, nil
end

function Backend.add_roles(self: Backend): (({ string } | false)?, string?, string?)
    local id, message = self:__board_id()
    if not id then
        return nil, message, nil
    end
    local granted, unread = self:__roles_granted()
    if granted then
        return {}, nil, nil
    end
    local reply, status, doc
    reply, message, status, doc = self:__request("POST", ROLES_PATH, { boards = { id } })
    if not reply then
        if status == FORBIDDEN and shape.field(doc, "code") == EXCEEDS_GRANT then
            local role = self:__role()
            return nil,
                core.transport_refusal(
                    core.TransportReason.ROLES_NOT_HELD,
                    { role = role, name = self.__opts.name, id = id }
                ),
                nil
        end
        local detail = shape.text(present(shape.field(doc, "message"))) or "no message"
        if status == NOT_FOUND then
            return nil,
                core.transport_refusal(
                    core.TransportReason.ROLES_NO_BOARD,
                    { name = self.__opts.name, message = detail }
                ),
                nil
        end
        if status == CONFLICT and shape.field(doc, "code") == QUOTA_EXCEEDED then
            return nil,
                core.transport_refusal(core.TransportReason.ROLES_QUOTA, { message = detail }),
                nil
        end
        local no_grant = status == FORBIDDEN
            and shape.field(doc, "code") == PERMISSION_DENIED
            and shape.field(doc, "permission") == ROLES_GRANT
            and present(shape.field(doc, "board_id")) == nil
        if no_grant and unread then
            return nil, unread, ROLES_UNREADABLE
        end
        if no_grant then
            return nil, message, ROLES_GRANT
        end
        return nil, message, nil
    end
    local created: { string } = {}
    for _, entry in ipairs(shape.items(shape.field(reply, "created"))) do
        local named = if type(entry) == "table" then shape.field(entry, "name") else entry
        if type(named) == "string" then
            created[#created + 1] = named
        end
    end
    return created, nil, nil
end

function Backend.board_seats(
    self: Backend
): ({ { name: string, role: string? } }?, string?, number?)
    local id, message = self:__board_id()
    if not id then
        return nil, message, nil
    end
    local reply, status
    reply, message, status = self:__object("GET", "/api/boards/" .. id .. "/seats")
    if not reply then
        return nil, message, status
    end
    local seats: { { name: string, role: string? } } = {}
    for _, seat in ipairs(rows(reply.seats)) do
        local name = shape.text(seat.name)
        if name then
            seats[#seats + 1] = { name = name, role = shape.text(seat.role) }
        end
    end
    return seats, nil, nil
end

function Backend.add_seats(
    self: Backend,
    names: { string }
): ({ string } | false | nil, string?, string?)
    local seats, message, status = self:board_seats()
    if not seats then
        return nil, message, if status == FORBIDDEN then SEATS_MANAGE else nil
    end
    local path = "/api/boards/" .. tostring(self.__id) .. "/seats"
    local held: { [string]: boolean } = {}
    for _, seat in ipairs(seats) do
        held[seat.name:lower()] = true
    end
    local reply
    local added: { string } = {}
    for _, name in ipairs(names) do
        if not held[name:lower()] then
            held[name:lower()] = true
            seats[#seats + 1] = { name = name, role = SEAT_ROLE }
            added[#added + 1] = name
        end
    end
    if #added == 0 then
        return added, nil, nil
    end
    reply, message, status = self:__request("PUT", path, { seats = seats })
    if not reply then
        return nil, message, if status == FORBIDDEN then SEATS_MANAGE else nil
    end
    return added, nil, nil
end

function Backend.add_column(self: Backend, name: string, is_done: boolean): (boolean?, string?)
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
    return true, nil
end

function Backend.rename_column(self: Backend, id: string, name: string): (boolean?, string?)
    local renamed, message = self:__request("PATCH", "/api/columns/" .. id, { name = name })
    if not renamed then
        return nil, message
    end
    return true, nil
end

function Backend.move_column(self: Backend, id: string, position: number): (boolean?, string?)
    local moved, message = self:__request("POST", "/api/columns/" .. id .. "/move", {
        position = position,
    })
    if not moved then
        return nil, message
    end
    return true, nil
end

function Backend.mark_done(self: Backend, id: string): (boolean?, string?)
    local done, message = self:__request("PATCH", "/api/columns/" .. id, { is_done = true })
    if not done then
        return nil, message
    end
    return true, nil
end

function Backend.mark_blocked(self: Backend, id: string): (boolean?, string?, boolean?)
    local done, message = self:__request("PATCH", "/api/columns/" .. id, { is_blocked = true })
    if not done then
        return nil, message, nil
    end
    return true, nil, true
end

---Set flags on the column named `name`.
---@param name the column to change
---@param fields the flags to send, by Pomb's column key
---@return whether the change was made
---@return why the change failed
function Backend.set_column(
    self: Backend,
    name: string,
    fields: { [string]: boolean }
): (boolean?, string?)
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
    return true, nil
end

function Backend.set_stage(self: Backend, id: string, stage: string): (boolean?, string?, boolean?)
    local done, message = self:__request("PATCH", "/api/columns/" .. id, { stage = stage })
    if not done then
        return nil, message, nil
    end
    return true, nil, true
end

function Backend.lock_outcomes(self: Backend, id: string): (boolean?, string?, boolean?)
    local done, message = self:__request("PATCH", "/api/columns/" .. id, { outcomes_locked = true })
    if not done then
        return nil, message, nil
    end
    return true, nil, true
end

function Backend.set_color(self: Backend, id: string, fields: core.ColorFields): (boolean?, string?)
    local board_id, message = self:__board_id()
    if not board_id then
        return nil, message
    end
    local body: Doc = {
        label = fields.label,
        description = fields.description,
        is_default = fields.is_default,
        enabled = fields.enabled,
    }
    local done
    done, message = self:__request("PATCH", "/api/boards/" .. board_id .. "/colors/" .. id, body)
    if not done then
        return nil, message
    end
    return true, nil
end

function Backend.bin(self: Backend, id: string): (boolean?, string?)
    local done, message = self:__request("DELETE", "/api/tasks/" .. id)
    if not done then
        return nil, message
    end
    return true, nil
end

function Backend.binned(
    self: Backend
): ({ { id: string, name: string, restores_to: string } }?, string?)
    local board_id, message = self:__board_id()
    if not board_id then
        return nil, message
    end
    local doc
    doc, message = self:__object("GET", "/api/boards/" .. board_id .. "/bin")
    if not doc then
        return nil, message
    end
    local found: { { id: string, name: string, restores_to: string } } = {}
    for _, task in ipairs(rows(doc.tasks)) do
        local task_id, task_name = shape.text(task.id), shape.text(task.name)
        local restores_to = shape.text(task.restores_to)
        if task_id and task_name and restores_to then
            found[#found + 1] = { id = task_id, name = task_name, restores_to = restores_to }
        end
    end
    return found, nil
end

function Backend.restore(self: Backend, id: string): (string?, string?)
    local doc, message = self:__object("POST", "/api/bin/" .. id .. "/restore")
    if not doc then
        return nil, message
    end
    return shape.text(doc.column_name), nil
end

function Backend.set_card(self: Backend, id: string, fields: core.CardFields): (boolean?, string?)
    local body: Doc = { name = fields.name, color_id = fields.color_id }
    local done, message = self:__request("PATCH", "/api/tasks/" .. id, body)
    if not done then
        return nil, message
    end
    return true, nil
end

return M
