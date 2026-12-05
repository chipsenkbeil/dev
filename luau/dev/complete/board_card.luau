--!strict
local dev_command = require("@dev/command")
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local hash = require("@dev/hash")
local lock = require("@dev/lock")
local runtime = require("@dev/runtime")

local FRESH_SECONDS = 60
local LOCK_SECONDS = 20
local STALE_TEMP_SECONDS = 600

local M = {}

local function cache_dir(): string
    local base = dev_os.getenv("XDG_CACHE_HOME") or ""
    if base == "" then
        base = (dev_os.getenv("HOME") or "") .. "/.cache"
    end
    return base .. "/dev"
end

---Return the cache file of a project's card list.
---@param root string the project root
---@return string path the file under the cache folder, named by a hash of the root
function M.cache_file(root: string): string
    return cache_dir() .. "/cards-" .. hash.sha256(root):sub(1, 16)
end

local function sweep(file: string)
    local dir, prefix = fs.dirname(file), fs.basename(file) .. "."
    for _, name in ipairs(fs.list(dir) or {}) do
        local digits = if name:sub(1, #prefix) == prefix
            then name:match("%.%d+%.(%d+)%.tmp$")
            else nil
        local stamp = if digits then tonumber(digits) else nil
        if stamp and os.time() - stamp > STALE_TEMP_SECONDS then
            fs.remove(dir .. "/" .. name)
        end
    end
end

---Write the cache from the card list of a project, the work of the detached refresh.
---@param root string the project root
---@param file string the cache file
---@return boolean written false when the card list could not be read or written
function M.refresh(root: string, file: string): boolean
    sweep(file)
    local out, code = dev_os.capture(
        { runtime.exe, "-C", root, "board", "ls" },
        { stderr = "null" }
    )
    fs.remove(file .. ".lock")
    if code ~= 0 then
        return false
    end
    local tmp = file .. "." .. dev_os.getpid() .. "." .. os.time() .. ".tmp"
    fs.mkdir(fs.dirname(file), { parents = true })
    if not fs.write(tmp, os.time() .. "\n" .. out) then
        return false
    end
    if not fs.move(tmp, file) then
        fs.remove(tmp)
        return false
    end
    return true
end

local function lock_is_live(stamp_file: string): boolean
    local digits = (fs.read(stamp_file) or ""):match("^%d+")
    local stamp = if digits then tonumber(digits) else nil
    return stamp ~= nil and os.time() - stamp < LOCK_SECONDS
end

local function start_refresh(root: string, file: string)
    fs.mkdir(fs.dirname(file), { parents = true })
    local guard = lock.try_lock(file .. ".guard")
    if not guard then
        return
    end
    local stamp_file = file .. ".lock"
    if not lock_is_live(stamp_file) then
        fs.write(stamp_file, tostring(os.time()))
        dev_os.spawn({ runtime.exe, "-C", root, "__complete", "--refresh-cards", file }, {
            detach = true,
            stdin = "null",
            stdout = "null",
            stderr = "null",
        })
    end
    guard:release()
end

---List the card ids the cache holds, and refresh the cache in the background when it is stale.
---@param ctx the completion context
---@return items an id and the rest of its line
function M.candidates(ctx: dev_command.CompleteCtx): { dev_command.CompleteItem }
    local file = M.cache_file(ctx.root)
    local text = fs.read(file)
    local digits = if text then text:match("^(%d+)\n") else nil
    local stamp = if digits then tonumber(digits) else nil
    if not stamp or os.time() - stamp >= FRESH_SECONDS then
        start_refresh(ctx.root, file)
    end
    local items: { dev_command.CompleteItem } = {}
    for line in (text or ""):gmatch("[^\n]+") do
        local id, rest = line:match("^(%x%x%x%x%x%x%x%x)%s+(.-)%s*$")
        if id then
            items[#items + 1] = { value = id, desc = rest }
        end
    end
    return items
end

return M
