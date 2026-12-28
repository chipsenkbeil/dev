--!strict
local core = require("@dev/board/core")
local os = require("@dev/os")
local dirs = require("@dev/dirs")
local fs = require("@dev/fs")
local hash = require("@dev/hash")

local TOKENS_DIR = "dev/tokens"
local SOON_SECONDS = 3600

---The role tokens `dev board token mint` keeps for runners: one file per
---agent name, named by a hash of the name, in a directory only the owner can
---enter. A file holds the token on its first line and the expiry, in Unix
---seconds, on its second. A minted role token adds its role on a third line,
---and a file with no third line holds no role.
local M = {}

export type Token = {
    ---the raw token
    token: string,
    ---the expiry in Unix seconds, 0 for none
    expires: number,
    ---the role the token was minted for, nil for a file with no role line
    role: string?,
}

---Find the directory that holds the token files.
---@return `dev/tokens` under `XDG_RUNTIME_DIR` when that is an absolute path, else under the state home
function M.dir(): string
    return (dirs.runtime() or dirs.state()) .. "/" .. TOKENS_DIR
end

---Name the file of an agent.
---@param name the agent's name, the `DEV_AGENT` value
---@return the file, under the token directory
function M.path(name: string): string
    return M.dir() .. "/" .. hash.sha256(name)
end

local function parse(text: string): Token?
    local token, expires, role = text:match("^([^\n]+)\n(%d+)\n([^\n]+)\n?$")
    if token and expires and role then
        return { token = token, expires = tonumber(expires) or 0, role = role }
    end
    token, expires = text:match("^([^\n]+)\n(%d+)\n?$")
    if token and expires then
        return { token = token, expires = tonumber(expires) or 0 }
    end
    return nil
end

---Write an agent's token file, mode 600 in a directory of mode 700.
---@param name the agent's name
---@param token the raw token
---@param expires the expiry in Unix seconds, 0 for none
---@param role the role the token was minted for, nil to write no role line
---@return ok true on success
---@return the lower layer's message, nil when the reason names the refusal
---@return the fixed reason it failed
---@return the path or directory the reason names
function M.write(
    name: string,
    token: string,
    expires: number,
    role: string?
): (true?, string?, core.FileReason?, string?)
    local path = M.path(name)
    local dir = M.dir()
    if
        os.run({ "sh", "-c", 'umask 077 && mkdir -p -- "$1" && chmod 700 "$1"', "sh", dir })
        ~= 0
    then
        return nil, nil, core.FileReason.MAKE_DIR, dir
    end
    local pending = path .. ".new"
    if os.run({ "sh", "-c", 'umask 077 && : >"$1"', "sh", pending }) ~= 0 then
        return nil, nil, core.FileReason.WRITE, path
    end
    local text = string.format("%s\n%d\n", token, expires)
    if role then
        text = text .. role .. "\n"
    end
    local ok, message = fs.write(pending, text)
    if not ok then
        fs.remove(pending)
        return nil, message, nil, nil
    end
    if os.run({ "mv", "-f", pending, path }) ~= 0 then
        fs.remove(pending)
        return nil, nil, core.FileReason.WRITE, path
    end
    return true, nil, nil, nil
end

---Read an agent's token file.
---@param name the agent's name
---@return the token, nil when there is no file or it cannot be read
---@return the lower layer's message, nil when the reason names the refusal
---@return why a file that exists cannot be used
---@return the path of that file
function M.read(name: string): (Token?, string?, core.FileReason?, string?)
    local path = M.path(name)
    if not fs.exists(path) then
        return nil, nil, nil, nil
    end
    local text = fs.read(path)
    local found = if text then parse(text) else nil
    if not found then
        return nil, nil, core.FileReason.NOT_TOKEN_FILE, path
    end
    return found, nil, nil, nil
end

---Delete an agent's token file.
---@param name the agent's name
---@return ok true when the file is gone, or there was none
---@return the lower layer's message, nil when the reason names the refusal
---@return the fixed reason it could not be deleted
---@return the path the reason names
function M.remove(name: string): (true?, string?, core.FileReason?, string?)
    local path = M.path(name)
    if not fs.exists(path) then
        return true, nil, nil, nil
    end
    if not fs.remove(path) then
        return nil, nil, core.FileReason.DELETE, path
    end
    return true, nil, nil, nil
end

---Delete every token file whose expiry has passed.
---@param now the time in Unix seconds
---@return how many files went
function M.sweep(now: number): number
    local dir = M.dir()
    local names = fs.list(dir)
    local removed = 0
    for _, entry in ipairs(names or {}) do
        local text = fs.read(dir .. "/" .. entry)
        local found = if text then parse(text) else nil
        if found and found.expires > 0 and found.expires <= now then
            fs.remove(dir .. "/" .. entry)
            removed = removed + 1
        end
    end
    return removed
end

---Count the token files that expire within an hour and those already expired.
---@param now the time in Unix seconds
---@return files that expire within the next hour
---@return files whose expiry has passed
function M.expiring(now: number): (number, number)
    local dir = M.dir()
    local soon, expired = 0, 0
    for _, entry in ipairs(fs.list(dir) or {}) do
        local text = fs.read(dir .. "/" .. entry)
        local found = if text then parse(text) else nil
        if found and found.expires > 0 then
            if found.expires <= now then
                expired = expired + 1
            elseif found.expires <= now + SOON_SECONDS then
                soon = soon + 1
            end
        end
    end
    return soon, expired
end

return M
