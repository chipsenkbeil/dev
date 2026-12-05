-- Run a released binary on the target the run names
local UPGRADE_FROM = "v0.1.13"

local function posix(tag)
    local verify = "dev release verify " .. tag .. " --upgrade-from " .. UPGRADE_FROM
    if ci.target:find("^freebsd") then
        verify = "su freebsd -c '" .. verify .. "'"
    elseif ci.target:find("linux") then
        verify = "useradd -m verifier && su verifier -c '" .. verify .. "'"
    end
    ci.sh(verify, { title = "Verify the release" })
end

local function windows(tag)
    ci.sh(
        "dev.exe release verify " .. tag .. " --upgrade-from " .. UPGRADE_FROM,
        { title = "Verify the release" }
    )
end

return {
    name = "verify",
    jobs = {
        verify = {
            title = "Verify the release on ${target} ${arch}",
            matrix = {
                { target = "linux", arch = "x86_64" },
                { target = "freebsd", arch = "x86_64" },
                { target = "windows", arch = "x86_64" },
                { target = "macos", arch = "x86_64" },
                { target = "macos", arch = "aarch64" },
            },
            run = function()
                if #ci.args ~= 1 then
                    error(
                        "Name the release tag after --, as in: ci run .ci/verify.lua --local -- v0.1.0"
                    )
                end
                if ci.target:find("^windows") then
                    windows(ci.args[1])
                else
                    posix(ci.args[1])
                end
            end,
        },
    },
}
