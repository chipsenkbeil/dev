--!strict
local core = require("@dev/board/core")
local os = require("@dev/os")
local http = require("@dev/http")
local json = require("@dev/json")

export type Reason =
    "unreachable"
    | "unreadable"
    | "refused"
    | "no_code"
    | "bad_token"
    | "denied"
    | "expired"
    | "unknown"
    | "quota"
local Reason: {
    UNREACHABLE: "unreachable",
    UNREADABLE: "unreadable",
    REFUSED: "refused",
    NO_CODE: "no_code",
    BAD_TOKEN: "bad_token",
    DENIED: "denied",
    EXPIRED: "expired",
    UNKNOWN: "unknown",
    QUOTA: "quota",
} =
    {
        UNREACHABLE = "unreachable",
        UNREADABLE = "unreadable",
        REFUSED = "refused",
        NO_CODE = "no_code",
        BAD_TOKEN = "bad_token",
        DENIED = "denied",
        EXPIRED = "expired",
        UNKNOWN = "unknown",
        QUOTA = "quota",
    }

local CONNECT_SECONDS = 10
local REQUEST_SECONDS = 30
local HTTP_ERROR = 400
local TOKEN_PATTERN = "^[%w%._~%+/=-]+$"
local SLOW_DOWN_SECONDS = 5
local DEFAULT_INTERVAL = 5
local STATUS_CODES = {
    [428] = "authorization_pending",
    [429] = "slow_down",
    [403] = "access_denied",
    [410] = "device_code_expired",
}
local FINAL: { [string]: Reason } = {
    access_denied = Reason.DENIED,
    device_code_expired = Reason.EXPIRED,
    invalid_grant = Reason.UNKNOWN,
    quota_exceeded = Reason.QUOTA,
}

---Pomb's device sign-in (RFC 8628), which hands the person who approves it in
---a browser a token for one run.
---
---The token lives in the returned string alone. It is in no argument list, no
---environment variable, no file and no output, and the code that redeems it
---goes only in the request body.
local M = {
    ---the reasons `pair` names when no token comes
    Reason = Reason,
}

export type Opts = {
    ---the server's base URL
    url: string,
    ---what the approver sees, 1 to 80 characters
    client_name: string,
    ---the scope asked for
    scope: string,
    ---prints one line
    say: (line: string) -> (),
}

export type Detail = {
    ---the server that did not answer
    url: string?,
    ---the curl exit code the transport failure stands for
    curl_exit: number?,
    ---the HTTP status of the reply
    status: number?,
    ---Pomb's message, ended with a period
    message: string?,
}

type Doc = { [string]: unknown }

local function post(url: string, body: string): (Doc?, number?, Reason?, Detail?)
    local answer, _, kind = http.request({
        method = "POST",
        url = url,
        headers = { ["Content-Type"] = "application/json" },
        body = body,
        timeout = REQUEST_SECONDS,
        connect_timeout = CONNECT_SECONDS,
    })
    if not answer then
        return nil, nil, Reason.UNREACHABLE, { url = url, curl_exit = core.curl_exit(kind) }
    end
    local doc: unknown = json.decode(answer.body)
    if type(doc) ~= "table" then
        return nil, nil, Reason.UNREADABLE, nil
    end

    -- Decoded JSON holds anything, and each field of a Doc is checked where it is read
    return doc :: Doc, answer.status, nil, nil
end

local function wait(seconds: number)
    os.run({ "sleep", string.format("%d", seconds) })
end

local function code_of(doc: Doc, status: number): string?
    local code = doc.code
    if type(code) == "string" then
        return code
    end
    return STATUS_CODES[status]
end

local function answered(status: number, doc: Doc): Detail
    local message = json.present(doc.message)
    local text: string? = if message ~= nil then tostring(message) else nil
    return { status = status, message = text }
end

---Pair with the server and wait for the person to approve.
---@param opts the server, the client's name, the scope and where to print
---@return token the token, to hold in memory
---@return why no token came
---@return the url and curl exit, or the status and Pomb's message, when the reason has one
function M.pair(opts: Opts): (string?, Reason?, Detail?)
    local start, status, failure, detail = post(
        opts.url .. "/api/v1/auth/device",
        assert(json.encode({ client_name = opts.client_name, scopes = { opts.scope } }))
    )
    if not start or not status then
        return nil, failure, detail
    end
    if status >= HTTP_ERROR then
        return nil, Reason.REFUSED, answered(status, start)
    end
    local device_code, user_code = start.device_code, start.user_code
    if type(device_code) ~= "string" or type(user_code) ~= "string" then
        return nil, Reason.NO_CODE, nil
    end
    opts.say(
        "Open "
            .. tostring(start.verification_url)
            .. " to approve the "
            .. opts.scope
            .. " sign-in."
    )
    opts.say("The code is " .. user_code .. ".")
    local interval = tonumber(start.interval_seconds) or DEFAULT_INTERVAL
    local budget = tonumber(start.expires_in_seconds) or 0
    local waited = 0
    local redeem = assert(json.encode({ device_code = device_code }))
    while true do
        wait(interval)
        waited = waited + interval
        local reply, reply_status, reply_failure, reply_detail =
            post(opts.url .. "/api/v1/auth/device/token", redeem)
        if not reply or not reply_status then
            return nil, reply_failure, reply_detail
        end
        local token = reply.token
        if reply_status < HTTP_ERROR and type(token) == "string" then
            if token:find(TOKEN_PATTERN) then
                return token, nil, nil
            end
            return nil, Reason.BAD_TOKEN, nil
        end
        local code = code_of(reply, reply_status)
        if code == "slow_down" then
            interval = interval + SLOW_DOWN_SECONDS
        elseif code ~= "authorization_pending" then
            local reason = if code then FINAL[code] else nil
            if not reason then
                return nil, Reason.REFUSED, answered(reply_status, reply)
            end
            return nil, reason, nil
        end
        if budget > 0 and waited > budget then
            return nil, Reason.EXPIRED, nil
        end
    end
end

return M
