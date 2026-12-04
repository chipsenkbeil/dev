--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_os = require("@dev/os")

local M = {}

---Find the directory that holds a user's state files.
---@return string dir the absolute XDG state variable when it is set, else `$HOME/.local/state`
function M.state_home()
    local home = dev_os.getenv("XDG_STATE_HOME")
    if not home or home:sub(1, 1) ~= "/" then
        home = (dev_os.getenv("HOME") or "") .. "/.local/state"
    end
    return home
end

---Find the directory that holds a user's config files.
---@return the absolute XDG config variable when it is set, else `$HOME/.config`
function M.config_home(): string
    local home = dev_os.getenv("XDG_CONFIG_HOME")
    if not home or home:sub(1, 1) ~= "/" then
        home = (dev_os.getenv("HOME") or "") .. "/.config"
    end
    return home
end

---Find the directory that holds a user's data files.
---@return the absolute XDG data variable when it is set, else `$HOME/.local/share`
function M.data_home(): string
    local home = dev_os.getenv("XDG_DATA_HOME")
    if not home or home:sub(1, 1) ~= "/" then
        home = (dev_os.getenv("HOME") or "") .. "/.local/share"
    end
    return home
end

return M
