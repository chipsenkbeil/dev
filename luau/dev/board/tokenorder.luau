--!strict
local dev_os = require("@dev/os")
local tokenfile = require("@dev/board/tokenfile")

local TOKEN_PATTERN = "^[%w%._~%+/=-]+$"
local KEY_VARIABLE = "DEV_AGENT_KEY"

---The order a board request picks its token in, shared by the request path and the claim
---keep-alive loop so that no caller falls back to another identity.
local M = {}

M.ISSUED_VARIABLE = "DEV_BOARD_TOKEN"
M.ISSUED_REFUSED = "The issued token in DEV_BOARD_TOKEN was refused by Pomb."
M.ISSUED_BAD = "DEV_BOARD_TOKEN holds a token that is not plain text."
M.FILE_UNUSABLE = "The role token file for DEV_AGENT expired or holds no usable token."
M.FILE_REFUSED = "The role token file for DEV_AGENT was refused by Pomb."
M.KEY_MISSING =
    "The agent key has no token file. It expired, it was revoked or its handle is wrong."
M.KEY_EXPIRED = "The agent key expired."
M.KEY_BAD = "The agent key file holds a token that is not plain text."
M.KEY_REFUSED = "The agent key was refused by Pomb."

M.Source = {
    KEY = "key",
    ISSUED = "issued",
    FILE = "file",
}

export type PickOpts = {
    ---true when a lead or standing token is configured
    configured: boolean?,
}

export type Picked = {
    ---the token, nil when none of the first three sources holds one
    token: string?,
    ---why a named source is not usable, which ends the pick with no fallback
    message: string?,
    ---the sentence a 401 shows for the token, nil when the token is a configured one
    refused: string?,
    ---one of `Source`, nil when no token was picked
    source: string?,
}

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
        return nil, M.KEY_MISSING
    end
    if found.expires > 0 and found.expires <= os.time() then
        return nil, M.KEY_EXPIRED
    end
    if not found.token:find(TOKEN_PATTERN) then
        return nil, M.KEY_BAD
    end
    return found.token, nil
end

---The role token a lead issued, from `DEV_BOARD_TOKEN`.
---@return the token, nil when the variable is unset or empty
---@return why the token is not usable
local function issued(): (string?, string?)
    local value = dev_os.getenv(M.ISSUED_VARIABLE)
    if not value or value == "" then
        return nil, nil
    end
    if not value:find(TOKEN_PATTERN) then
        return nil, M.ISSUED_BAD
    end
    return value, nil
end

---Pick the token of a board request: the agent key, then the issued token, then the role token
---file, and the caller reads the configured token when nothing here holds one.
---
---A source that is named and not usable ends the pick with its message, never with another token.
---@param role_file reads the role token file, nil token and nil message when there is none
---@param opts `configured` skips the issued token and the role file
---@return the pick
function M.pick(role_file: () -> (string?, string?), opts: PickOpts?): Picked
    local configured = opts and opts.configured
    local token, message = keyed()
    if message then
        return { message = message }
    end
    if token then
        return { token = token, refused = M.KEY_REFUSED, source = M.Source.KEY }
    end
    if configured then
        return {}
    end
    token, message = issued()
    if message then
        return { message = message }
    end
    if token then
        return { token = token, refused = M.ISSUED_REFUSED, source = M.Source.ISSUED }
    end
    token, message = role_file()
    if message then
        return { message = message }
    end
    if token then
        return { token = token, refused = M.FILE_REFUSED, source = M.Source.FILE }
    end
    return {}
end

return M
