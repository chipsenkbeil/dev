--!strict
local dev_os = require("@dev/os")

local M = {}

---Find the directory that holds a user's state files.
---@return string dir the absolute XDG state variable when it is set, else `$HOME/.local/state`
function M.state_home(): string
    local home = dev_os.getenv("XDG_STATE_HOME")
    if home and home:sub(1, 1) == "/" then
        return home
    end
    return (dev_os.getenv("HOME") or "") .. "/.local/state"
end

---Find the directory that holds a user's config files.
---@return the absolute XDG config variable when it is set, else `$HOME/.config`
function M.config_home(): string
    local home = dev_os.getenv("XDG_CONFIG_HOME")
    if home and home:sub(1, 1) == "/" then
        return home
    end
    return (dev_os.getenv("HOME") or "") .. "/.config"
end

---Find the directory that holds a user's data files.
---@return the absolute XDG data variable when it is set, else `$HOME/.local/share`
function M.data_home(): string
    local home = dev_os.getenv("XDG_DATA_HOME")
    if home and home:sub(1, 1) == "/" then
        return home
    end
    return (dev_os.getenv("HOME") or "") .. "/.local/share"
end

return M
