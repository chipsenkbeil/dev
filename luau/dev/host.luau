--!strict
local os = require("@dev/os")

local M = {}

---The kernel names `kernel` answers with, as `uname -s` prints them.
M.Kernel = {
    DARWIN = "Darwin",
    LINUX = "Linux",
    WINDOWS = "Windows",
}

local function given(name: string): string?
    local value = os.getenv(name)
    if value == nil or value == "" then
        return nil
    end
    return value
end

---Name the kernel this host runs, as `uname -s` prints it.
---
---`DEV_HOST_KERNEL` replaces the answer, so a suite can run as another OS.
---@return `Linux`, `Darwin` or `Windows`, or the variable's value when it is set
function M.kernel(): string
    return given("DEV_HOST_KERNEL") or os.name()
end

---Name the machine this host runs on, as Rust's target names its architecture.
---
---`DEV_HOST_ARCH` replaces the answer, so a suite can run as another machine.
---@return `x86_64` or `aarch64`, or the variable's value when it is set
function M.arch(): string
    return given("DEV_HOST_ARCH") or os.arch()
end

return M
