--!strict
local command = require("@dev/command")
local os = require("@dev/os")
local fs = require("@dev/fs")
local hash = require("@dev/hash")
local http = require("@dev/http")

local REPO = "chipsenkbeil/dev"
local CONNECT_TIMEOUT_SECONDS = 15
local MAX_TIME_SECONDS = 600

---The mode of a runnable file, 0755.
local EXECUTABLE_MODE = 493

local TRIPLES: { [string]: { [string]: string } } = {
    Linux = { x86_64 = "x86_64-unknown-linux-musl" },
    Darwin = { x86_64 = "x86_64-apple-darwin", aarch64 = "aarch64-apple-darwin" },
    freebsd = { x86_64 = "x86_64-unknown-freebsd" },
    Windows = { x86_64 = "x86_64-pc-windows-msvc" },
}

local M = { EXECUTABLE_MODE = EXECUTABLE_MODE, REPO = REPO }

local function set(name: string): string?
    local value = os.getenv(name)
    if value == nil or value == "" then
        return nil
    end
    return value
end

local function repo(): string
    return set("GITHUB_REPOSITORY") or REPO
end

local function base_url(tag: string): string
    return set("DEV_RELEASE_URL") or `https://github.com/{repo()}/releases/download/{tag}`
end

local function fetch(url: string, path: string)
    local reply = http.download({
        url = url,
        path = path,
        timeout = MAX_TIME_SECONDS,
        connect_timeout = CONNECT_TIMEOUT_SECONDS,
    })
    if reply == nil or reply.status < 200 or reply.status >= 300 then
        command.die(`Could not download {url}.`)
    end
end

local function listed(sums: string, name: string): string
    for line in (fs.read(sums) or ""):gmatch("[^\r\n]+") do
        local digest, file = line:match("^(%x+)%s+%*?(.+)$")
        if digest and file == name then
            return digest:lower()
        end
    end
    return command.die(`SHA256SUMS does not list {name}.`)
end

---Give the address of the API call that names the latest release.
---@return string url `DEV_RELEASE_API` when set, else the GitHub latest release call
function M.api_url()
    return set("DEV_RELEASE_API") or `https://api.github.com/repos/{repo()}/releases/latest`
end

---Give the address of the API call that names the release `tag`.
---@param tag the release tag
---@return the GitHub call for that tag, which holds the same `tag_name` field as the latest call
function M.tag_api_url(tag: string): string
    return `https://api.github.com/repos/{repo()}/releases/tags/{tag}`
end

---Name the asset of a release that this machine runs.
---@param tag the release tag
---@return the asset's file name
function M.asset_name(tag: string): string
    local system, arch = os.name(), os.arch()
    local triple = TRIPLES[system] and TRIPLES[system][arch]
    if not triple then
        return command.die(`The release holds no binary for {system} on {arch}.`)
    end
    return `dev-{tag}-{triple}{if system == "Windows" then ".exe" else ""}`
end

---Download the asset of `tag` and `SHA256SUMS` into `dir`, and check the asset against its line.
---`DEV_RELEASE_URL` replaces the folder the files come from.
---@param tag the release tag
---@param dir an existing folder to hold both files
---@return the path of the checked asset
---@return the checked hash
---@return the asset's file name
function M.download(tag: string, dir: string): (string, string, string)
    local name = M.asset_name(tag)
    local base = base_url(tag)
    local binary, sums = `{dir}/{name}`, `{dir}/SHA256SUMS`
    fetch(`{base}/SHA256SUMS`, sums)
    fetch(`{base}/{name}`, binary)

    local want = listed(sums, name)
    local got = assert(hash.sha256_file(binary))
    if got ~= want then
        command.die(
            `The asset {name} does not match SHA256SUMS: it lists {want}, the download is {got}.`
        )
    end
    return binary, got, name
end

---Make a downloaded asset runnable on this machine.
---@param binary path of the asset
function M.make_runnable(binary: string)
    if os.name() ~= "Windows" then
        assert(fs.chmod(binary, EXECUTABLE_MODE))
    end
end

---Run `binary` and return what it prints, stopping the command when it fails.
---@param binary path of the binary
---@param argv its arguments
---@param what the step's name for the message
---@param cwd the folder to run it in
---@param env variables to set over dev's own
---@return the output without trailing white space
function M.run_binary(
    binary: string,
    argv: { string },
    what: string,
    cwd: string?,
    env: { [string]: number | string }?
): string
    local out, code = os.capture(
        { binary, table.unpack(argv) },
        { stderr = "stdout", cwd = cwd, env = env }
    )
    if code ~= 0 then
        command.die(`The binary did not run {what}: {out}`)
    end
    return (out:gsub("%s+$", ""))
end

return M
