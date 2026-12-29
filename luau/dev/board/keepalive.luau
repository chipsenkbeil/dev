--!strict
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local http = require("@dev/http")
local gateway = require("@dev/board/gateway")
local keychain = require("@dev/board/keychain")
local passlock = require("@dev/board/passlock")
local secretref = require("@dev/board/secretref")
local activity = require("@dev/board/activity")
local tokenorder = require("@dev/board/tokenorder")

local FAILED_SUFFIX = ".failed"
local CONNECT_SECONDS = 10
local REQUEST_SECONDS = 30
local UNAUTHORIZED = 401
local SUCCESS_LOW, SUCCESS_HIGH = 200, 299
local CLIENT_LOW, CLIENT_HIGH = 400, 499
local TOKEN_PATTERN = "^[%w%._~%+/=-]+$"

---The loop that renews a claim on Pomb every tick while its state file still
---holds the claim's fence, started by `dev board take` as its own process.
local M = {}

export type Args = {
    ---the claim's state file
    state: string,
    ---the card's full id
    card: string,
    ---the fence of the claim
    fence: string,
    ---the most renewals to send
    ticks: number,
    ---the server's base URL
    url: string,
    ---the reference of the token, `pass:<entry>`, `keychain:`, `age:`, `env:`, `file:` or `sops:`
    reference: string,
    ---the seconds between two renewals
    tick: number,
    ---the holder's name
    name: string,
    ---the lease in seconds each renewal asks for
    lease: string,
    ---the role token file of the holder
    tokenfile: string?,
    ---the seconds without a dev command after which the loop ends, nil to run until the ticks end
    idle: number?,
    ---the activity stamp file of the holder's name
    seen: string?,
    ---the activity stamp file of the card
    card_seen: string?,
}

local function holds(state: string, fence: string): boolean
    local text = fs.read(state)
    if not text then
        return false
    end
    return ("\n" .. text .. "\n"):find("\nfence=" .. fence .. "\n", 1, true) ~= nil
end

local function nap(seconds: number)
    local sleeper = dev_os.spawn({ "sleep", tostring(seconds) })
    if not sleeper then
        dev_os.nap(seconds)
    elseif sleeper:wait() == nil then
        sleeper:kill()
    end
end

local function filed(path: string): string?
    local text = fs.read(path) or ""
    local token, expires = text:match("^([^\n]*)\n?([^\n]*)")
    if not token or not expires or not expires:find("^%d+$") then
        return nil
    end
    local deadline = tonumber(expires)
    if expires ~= "0" and deadline and deadline <= os.time() then
        return nil
    end
    return token
end

type Read = {
    ---the token to send, nil when none was found
    token: string?,
    ---where a pass entry came from, nil for any other source
    origin: string?,
    ---why a named token source is not usable
    message: string?,
    ---the sentence a 401 shows for the token
    refused: string?,
}

local function read_token(args: Args): Read
    local picked = tokenorder.pick(function(): (string?, string?)
        if not args.tokenfile or args.tokenfile == "" or not fs.is_file(args.tokenfile) then
            return nil, nil
        end
        local token = filed(args.tokenfile)
        return token, if token then nil else tokenorder.FILE_UNUSABLE
    end)
    if picked.message or picked.token then
        return { token = picked.token, message = picked.message, refused = picked.refused }
    end
    local entry = args.reference:match("^pass:(.+)$")
    if not entry then
        return { token = (secretref.read(args.reference)) }
    end
    local token, _, source = passlock.read(entry)
    return { token = token, origin = source }
end

local function record(args: Args, text: string)
    fs.append(args.state .. FAILED_SUFFIX, `{os.time()} {text}\n`)
end

local function renew(args: Args, token: string): number?
    local answer = http.request({
        method = "POST",
        url = args.url .. "/api/tasks/" .. args.card .. "/owner/renew",
        headers = {
            Authorization = "Bearer " .. token,
            ["Content-Type"] = "application/json",
            ["If-Owner-Fence"] = args.fence,
        },
        body = '{"name":"' .. args.name .. '","ttl_seconds":' .. args.lease .. "}",
        timeout = REQUEST_SECONDS,
        connect_timeout = CONNECT_SECONDS,
    })
    return answer and answer.status
end

local function renew_retrying(args: Args, token: string): number?
    local status: number?
    for attempt = 1, gateway.ATTEMPTS do
        status = renew(args, token)
        if status and status >= SUCCESS_LOW and status <= SUCCESS_HIGH then
            return status
        end
        fs.append(args.state .. FAILED_SUFFIX, `{os.time()} {status or "none"}\n`)
        if not gateway.retryable(status) then
            return status
        end
        if attempt < gateway.ATTEMPTS then
            nap(gateway.pause(attempt, args.tick))
        end
    end
    return status
end

local function stamps(args: Args): { string }
    local paths: { string } = {}
    for _, path in ipairs({ args.seen, args.card_seen }) do
        if path and path ~= "" then
            paths[#paths + 1] = path
        end
    end
    return paths
end

---Renew a claim until its state file loses the fence, Pomb refuses a renewal, nobody worked on
---it for the idle limit or the ticks run out, then delete the state file if it still holds the
---fence.
---@param args what the loop renews and how often
---@return code 0, while TERM, INT or HUP raise the interrupt out of it
function M.run(args: Args): number
    local healed = false
    local n = 0
    local started = os.time()
    local watched = if args.idle then stamps(args) else {}
    while n < args.ticks do
        nap(args.tick)
        if not holds(args.state, args.fence) then
            return 0
        end
        if args.idle and #watched > 0 and activity.quiet(watched, started, args.idle) then
            break
        end
        local read = read_token(args)
        local token, origin = read.token, read.origin
        if read.message then
            record(args, read.message)
        elseif token and token:find(TOKEN_PATTERN) then
            local status = renew_retrying(args, token)
            if status and status >= SUCCESS_LOW and status <= SUCCESS_HIGH then
                healed = false
                fs.write(args.state .. ".beat", os.time() .. "\n")
            elseif status == UNAUTHORIZED then
                if read.refused then
                    record(args, read.refused)
                end
                if origin ~= passlock.Source.KEYCHAIN or healed then
                    break
                end
                healed = true
                if keychain.drop(args.reference:sub(#"pass:" + 1)) ~= 0 then
                    break
                end
            elseif status and status >= CLIENT_LOW and status <= CLIENT_HIGH then
                break
            end
        end
        n = n + 1
    end
    if holds(args.state, args.fence) then
        fs.remove(args.state)
    end
    return 0
end

return M
