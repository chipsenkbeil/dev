--!strict
local command = require("@dev/command")
local os = require("@dev/os")
local text = require("@dev/text")
local fs = require("@dev/fs")
local http = require("@dev/http")
local json = require("@dev/json")
local releasefile = require("@dev/releasefile")
local runtime = require("@dev/runtime")
local shape = require("@dev/shape")
local version = require("@dev/version")

local LATEST_SECONDS = 30

local M = {}

---Tell whether `path` is a binary that cargo built, which lives under a `target` folder beside a
---`Cargo.toml`.
---@param path the path of the binary, with `/` or `\` between names
---@param exists how to tell a file exists, `fs.exists` by default
---@return built whether the binary is a cargo build
function M.cargo_build(path: string, exists: ((string) -> boolean)?): boolean
    exists = exists or fs.exists
    local dir = fs.dirname((path:gsub("\\", "/")))
    while dir ~= fs.dirname(dir) do
        local parent = fs.dirname(dir)
        if fs.basename(dir) == "target" and exists(`{parent}/Cargo.toml`) then
            return true
        end
        dir = parent
    end
    return false
end

---Tell whether the installed dev is at the latest release or newer.
---@param printed what `dev --version` prints, such as `dev v0.2.0-pre.1`
---@param latest the latest release version without a leading `v`
---@return current whether nothing newer exists, nil when a version is malformed
---@return reason why `current` is nil
function M.is_current(printed: string, latest: string): (boolean?, string?)
    local installed = printed:gsub("^dev%s+", ""):gsub("^v", "")
    local core = installed:gsub("[%-+].*$", "")
    local order, _, detail = version.compare(core, latest)
    if not order then
        return nil, `Could not compare the version {detail} with {latest}.`
    end
    if order == 0 and installed:gsub("%+.*$", "") ~= core then
        return false, nil
    end
    return order >= 0, nil
end

---Read the tag of the latest release that is not a pre-release.
---@return tag the release tag
---@return bare the tag without a leading `v`
local function latest(): (string, string)
    local url = releasefile.api_url()
    local sent = http.request({ method = "GET", url = url, timeout = LATEST_SECONDS })
    local reply = if sent == nil
            or sent.status < 200
            or sent.status >= 300
        then command.die(`Could not read the latest release from {url}.`)
        else sent
    local doc: unknown = json.decode(reply.body)
    local named = shape.field(doc, "tag_name")
    local tag = if type(named) == "string"
        then named
        else command.die(`The reply from {url} names no release tag.`)
    local bare = tag:gsub("^v", "")
    if not version.compare(bare, bare) then
        command.die(`The latest release tag {tag} is not a MAJOR.MINOR.PATCH version.`)
    end
    return tag, bare
end

---Remove each aside binary an earlier upgrade left, `exe.old` and `exe.old.N`, and skip one that
---cannot be removed, such as a binary Windows still runs.
---@param exe canonical path of the running binary
local function sweep(exe: string)
    local dir, base = fs.dirname(exe), fs.basename(exe)
    local names = fs.list(dir)
    if not names then
        return
    end
    for _, name in names do
        local rest = if name:sub(1, #base + 4) == base .. ".old" then name:sub(#base + 5) else nil
        if rest == "" or (rest ~= nil and rest:match("^%.%d+$")) then
            fs.remove(`{dir}/{name}`)
        end
    end
end

---Pick where the running binary goes aside, `exe.old` else `exe.old.N` with the lowest free N.
---@param exe canonical path of the running binary
---@return path the first aside path that is free
local function aside_path(exe: string): string
    local path, n = exe .. ".old", 0
    while fs.exists(path) do
        n += 1
        path = `{exe}.old.{n}`
    end
    return path
end

---Put `binary` in place of `exe`, keeping the old one beside it until the swap works.
---@param binary the checked new binary
---@param exe canonical path of the running binary
---@param move how to move a file, `fs.move` by default
---@return why the swap failed, nil when it worked
function M.swap(
    binary: string,
    exe: string,
    move: ((from: string, to: string) -> (boolean?, string?, ...unknown))?
): string?
    move = move or fs.move
    local staged = exe .. ".new"
    fs.remove(staged)
    sweep(exe)
    local old = aside_path(exe)
    local moved, why = move(binary, staged)
    if not moved then
        return text.sentence(`Could not place the new binary beside {exe}: {why}`)
    end
    releasefile.make_runnable(staged)

    local aside, aside_why = move(exe, old)
    if not aside then
        fs.remove(staged)
        return text.sentence(`Could not move {exe} aside: {aside_why}`)
    end
    local placed, placed_why = move(staged, exe)
    if not placed then
        local restored, restored_why = move(old, exe)
        fs.remove(staged)
        if not restored then
            return text.sentence(
                `Could not replace {exe}: {placed_why}. Moving the old binary back failed too: {restored_why}. Restore it by hand from {old}`
            )
        end
        return text.sentence(`Could not replace {exe}. The old binary stays: {placed_why}`)
    end
    fs.remove(old)
    return nil
end

---Replace the running binary with the latest release.
---@return code the exit code
function M.run(): number
    -- Refuse to replace a binary that is not an installed release
    local exe = runtime.exe
    if exe == "" then
        command.die("dev cannot tell where it is installed, so it will not replace itself.")
    end
    if M.cargo_build(exe) then
        command.die(`{exe} is a cargo build, not an installed release binary.`)
    end

    -- Stop when the installed release is already the latest
    local tag, bare = latest()
    local printed = os.capture({ exe, "--version" }, { stderr = "null" }):gsub("%s+$", "")
    local current, reason = M.is_current(printed, bare)
    if current == nil then
        command.die(tostring(reason))
    end
    if current then
        command.say(`{printed} is current, the latest release is {tag}.`)
        return 0
    end

    -- Fetch the release into a directory removed on exit
    local dir = assert(fs.mktemp({ prefix = "upgrade", dir = true }))
    os.on_exit(function()
        fs.remove(dir, { recursive = true })
    end)
    local binary, got, name = releasefile.download(tag, dir)
    command.say(`checksum {got}  {name}`)

    -- Check the download is the release it claims before it replaces anything
    releasefile.make_runnable(binary)
    local new = releasefile.run_binary(binary, { "--version" }, "--version", dir)
    if new ~= "dev " .. tag then
        command.die(`The binary prints {new} from --version, not dev {tag}.`)
    end

    -- Swap the new binary in only after it has run
    local problem = M.swap(binary, exe)
    if problem then
        command.die(problem)
    end
    command.say(`{printed} upgraded to {new} at {exe}.`)
    return 0
end

return M
