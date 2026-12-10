--!strict
local M = {}

export type Scope = "system" | "user" | "third_party"

type ScopeSet = {
    ---the OS package manager installs it, with root
    SYSTEM: Scope,
    ---the user installs it into their home
    USER: Scope,
    ---a package manager the OS does not ship installs it
    THIRD_PARTY: Scope,
}

local Scope: ScopeSet = { SYSTEM = "system", USER = "user", THIRD_PARTY = "third_party" }
M.Scope = Scope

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

type ChannelSet = {
    ---a plain package of the primary manager
    BARE: Channel,
    ---a Homebrew cask
    CASK: Channel,
    ---a Homebrew tap
    TAP: Channel,
    ---an Arch user repository package
    AUR: Channel,
    ---a Fedora COPR package
    COPR: Channel,
    ---a crate
    CARGO: Channel,
    ---a Flatpak app
    FLATPAK: Channel,
    ---a LuaRocks rock
    LUAROCKS: Channel,
    ---a release archive
    RELEASE: Channel,
    ---an install script
    SCRIPT: Channel,
    ---a tool the system provides
    SYSTEM: Channel,
}

local Channel: ChannelSet = {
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
M.Channel = Channel

export type Manager = "brew" | "pacman" | "dnf" | "apt" | "darwin-x86_64"

type ManagerSet = {
    ---Homebrew
    BREW: Manager,
    ---pacman
    PACMAN: Manager,
    ---dnf
    DNF: Manager,
    ---apt
    APT: Manager,
    ---the Intel macOS release platform
    DARWIN_X86_64: Manager,
}

local Manager: ManagerSet = {
    BREW = "brew",
    PACMAN = "pacman",
    DNF = "dnf",
    APT = "apt",
    DARWIN_X86_64 = "darwin-x86_64",
}
M.Manager = Manager

export type LinuxManager = {
    ---the binary whose presence picks the manager
    binary: string,
    ---the manager the binary stands for
    manager: Manager,
}

---The package manager each binary on PATH stands for, in the order they are tried on Linux.
local LINUX_MANAGERS: { LinuxManager } = {
    { binary = "pacman", manager = Manager.PACMAN },
    { binary = "dnf", manager = Manager.DNF },
    { binary = "apt-get", manager = Manager.APT },
}
M.LINUX_MANAGERS = LINUX_MANAGERS

export type Verb = "install" | "reinstall"

type VerbSet = {
    ---install what is missing
    INSTALL: Verb,
    ---install again what is present
    REINSTALL: Verb,
}

local Verb: VerbSet = { INSTALL = "install", REINSTALL = "reinstall" }
M.Verb = Verb

---The binary column value that means there is no command to probe.
M.NO_PROBE_BINARY = "-"

---The drivers that have a module, by name.
local DRIVERS: { [string]: boolean } = {
    [Manager.BREW] = true,
    [Manager.PACMAN] = true,
    [Manager.DNF] = true,
    [Manager.APT] = true,
    [Channel.CARGO] = true,
    [Channel.LUAROCKS] = true,
    [Channel.SCRIPT] = true,
    [Channel.RELEASE] = true,
    [Channel.SYSTEM] = true,
}
M.DRIVERS = DRIVERS

type Route = {
    ---who installs the channel
    scope: Scope,
    ---the driver of its own, nil for the primary manager
    driver: Channel?,
}

local ROUTES: { [string]: Route } = {
    [Channel.CARGO] = { scope = Scope.USER, driver = Channel.CARGO },
    [Channel.FLATPAK] = { scope = Scope.USER, driver = Channel.FLATPAK },
    [Channel.SCRIPT] = { scope = Scope.USER, driver = Channel.SCRIPT },
    [Channel.RELEASE] = { scope = Scope.USER, driver = Channel.RELEASE },
    [Channel.SYSTEM] = { scope = Scope.USER, driver = Channel.SYSTEM },
    [Channel.LUAROCKS] = { scope = Scope.THIRD_PARTY, driver = Channel.LUAROCKS },
    [Channel.AUR] = { scope = Scope.THIRD_PARTY },
    [Channel.COPR] = { scope = Scope.THIRD_PARTY },
}

---Decide who installs a channel and which driver handles it.
---
---A channel with no driver of its own, and every unknown one, goes to the primary manager.
---@param channel the cell's channel
---@param manager the primary manager of this OS
---@return the party that installs it
---@return the driver's name, `brew` for `dev.pkg.brew`
function M.route(channel: string, manager: string): (Scope, string)
    local route = ROUTES[channel]
    if not route then
        return Scope.SYSTEM, manager
    end
    return route.scope, route.driver or manager
end

return M
