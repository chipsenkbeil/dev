--!nonstrict
-- Strict typing is adopted folder by folder.
local M = {}

export type Scope = "system" | "user" | "third_party"

M.Scope = { SYSTEM = "system", USER = "user", THIRD_PARTY = "third_party" }

export type Channel =
    ""
    | "cask"
    | "tap"
    | "aur"
    | "copr"
    | "cargo"
    | "flatpak"
    | "luarocks"
    | "release"
    | "script"
    | "system"

M.Channel = {
    BARE = "",
    CASK = "cask",
    TAP = "tap",
    AUR = "aur",
    COPR = "copr",
    CARGO = "cargo",
    FLATPAK = "flatpak",
    LUAROCKS = "luarocks",
    RELEASE = "release",
    SCRIPT = "script",
    SYSTEM = "system",
}

export type Manager = "brew" | "pacman" | "dnf" | "apt" | "darwin-x86_64"

M.Manager = {
    BREW = "brew",
    PACMAN = "pacman",
    DNF = "dnf",
    APT = "apt",
    DARWIN_X86_64 = "darwin-x86_64",
}

---The package manager each binary on PATH stands for, in the order they are tried on Linux.
M.LINUX_MANAGERS = {
    { binary = "pacman", manager = M.Manager.PACMAN },
    { binary = "dnf", manager = M.Manager.DNF },
    { binary = "apt-get", manager = M.Manager.APT },
}

export type Verb = "install" | "reinstall"

M.Verb = { INSTALL = "install", REINSTALL = "reinstall" }

---The binary column value that means there is no command to probe.
M.NO_PROBE_BINARY = "-"

---The drivers that have a module, by name.
M.DRIVERS = {
    [M.Manager.BREW] = true,
    [M.Manager.PACMAN] = true,
    [M.Manager.DNF] = true,
    [M.Manager.APT] = true,
    [M.Channel.CARGO] = true,
    [M.Channel.LUAROCKS] = true,
    [M.Channel.SCRIPT] = true,
    [M.Channel.RELEASE] = true,
    [M.Channel.SYSTEM] = true,
}

local C, S = M.Channel, M.Scope
local ROUTES = {
    [C.CARGO] = { scope = S.USER, driver = C.CARGO },
    [C.FLATPAK] = { scope = S.USER, driver = C.FLATPAK },
    [C.SCRIPT] = { scope = S.USER, driver = C.SCRIPT },
    [C.RELEASE] = { scope = S.USER, driver = C.RELEASE },
    [C.SYSTEM] = { scope = S.USER, driver = C.SYSTEM },
    [C.LUAROCKS] = { scope = S.THIRD_PARTY, driver = C.LUAROCKS },
    [C.AUR] = { scope = S.THIRD_PARTY },
    [C.COPR] = { scope = S.THIRD_PARTY },
}

---Decide who installs a channel and which driver handles it.
---
---A channel with no driver of its own, and every unknown one, goes to the primary manager.
---@param channel string the cell's channel
---@param manager Manager the primary manager of this OS
---@return Scope scope the party that installs it
---@return string driver the driver's name, `brew` for `dev.pkg.brew`
function M.route(channel, manager)
    local route = ROUTES[channel]
    if not route then
        return S.SYSTEM, manager
    end
    return route.scope, route.driver or manager
end

return M
