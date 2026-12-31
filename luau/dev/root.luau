--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")

---The reasons `manifest_copy` refuses a manifest.
export type Reason =
    "open"
    | "not_regular"
    | "ownership"
    | "too_large"
    | "long_line"
    | "temp"
    | "write"

local Reason = {
    OPEN = "open",
    NOT_REGULAR = "not_regular",
    OWNERSHIP = "ownership",
    TOO_LARGE = "too_large",
    LONG_LINE = "long_line",
    TEMP = "temp",
    WRITE = "write",
}

local MAX_BYTES = 262144
local MAX_LINE_BYTES = 4096
local WRITABLE_BY_OTHERS = 18
local STICKY = 512
local GROUP_OTHER_BITS = 63
local MANIFEST_NAME = "tools.tsv"
local PINS_NAME = "releases.tsv"
local TEMP_TEMPLATE = "/tmp/dev-tools.XXXXXX"

local M = {
    DRIVER = "__pkg",
    Reason = Reason,
    MAX_BYTES = MAX_BYTES,
    MAX_LINE_BYTES = MAX_LINE_BYTES,
}

---Say whether dev may run these command words as root.
---@param words the command words, a command and its subcommand
---@return true for `project tools install`, `project tools check` and the root-owned `__pkg` driver
function M.allowed(words: { string }): boolean
    if words[1] == M.DRIVER then
        return M.driver_manifest_ok(words)
    end
    return words[1] == "project"
        and words[2] == "tools"
        and (words[3] == "install" or words[3] == "check")
end

---The usage line of each command root may run
local USAGE = {
    ["project tools check"] = "usage: dev project tools check [--group NAME]",
    ["project tools install"] = "usage: dev project tools install [--system or --user] "
        .. "[--group NAME] [--dry-run] [--force] [tool...]",
}

---Return the usage line a root run prints under a usage error.
---@param words the command words, one of the two root may run
---@return the accepted form, nil for any other command
function M.usage(words: { string }): string?
    return USAGE[table.concat(words, " ")]
end

type Stat = {
    ---the owner's user id
    uid: number,
    ---the permission bits
    mode: number,
    ---the size in bytes
    size: number,
    ---the kind of entry, one of `fs.Kind`
    kind: string,
}

local function root_owned(stat: Stat?, linked: boolean?): boolean
    return stat ~= nil and (linked or stat.kind ~= fs.Kind.LINK) and stat.uid == 0
end

local function check_strict(path: string): (Reason?, string?)
    local stat = fs.stat(path)
    if not stat or not root_owned(stat) or bit32.band(stat.mode, WRITABLE_BY_OTHERS) ~= 0 then
        return Reason.OWNERSHIP, path
    end
    return nil, nil
end

local function check_ancestor(path: string, linked: boolean?): (Reason?, string?)
    local stat = fs.stat(path)
    if not stat then
        return Reason.OWNERSHIP, path
    end
    local sticky = bit32.band(stat.mode, STICKY) ~= 0
    if
        not root_owned(stat, linked)
        or (bit32.band(stat.mode, WRITABLE_BY_OTHERS) ~= 0 and not sticky)
    then
        return Reason.OWNERSHIP, path
    end
    return nil, nil
end

local function check_chain(root: string, manifest: string): (Reason?, string?)
    local owned_paths = { manifest, root .. "/.dev", root }
    for _, path in ipairs(owned_paths) do
        local reason, detail = check_strict(path)
        if reason then
            return reason, detail
        end
    end
    local dir = fs.dirname(root)
    while dir ~= "/" and dir ~= "." do
        local reason, detail = check_ancestor(dir)
        if reason then
            return reason, detail
        end
        dir = fs.dirname(dir)
    end
    return check_ancestor("/")
end

local function ancestors_ok(path: string, linked: boolean?): boolean
    local ancestor = fs.dirname(path)
    while ancestor ~= "/" and ancestor ~= "." do
        if check_ancestor(ancestor, linked) then
            return false
        end
        ancestor = fs.dirname(ancestor)
    end
    return check_ancestor("/", linked) == nil
end

---Say whether a file is root's, not a link and not writable by group or others.
---@param stat the file's `fs.stat` result
---@return true for a file only root can have written
function M.owned_quietly(stat: Stat?): boolean
    return stat ~= nil
        and stat.kind ~= fs.Kind.LINK
        and stat.kind == fs.Kind.FILE
        and stat.uid == 0
        and bit32.band(stat.mode, WRITABLE_BY_OTHERS) == 0
end

---Say whether a `__pkg` call names a manifest that only root can have written.
---@param words the words of the call, `__pkg` first
---@return true when a check or install names a root-owned file no one else can write
function M.driver_manifest_ok(words: { string }): boolean
    local manifest: string?
    for i = 2, #words do
        if words[i] == "--log-file" then
            return false
        end
    end
    for i = 2, #words - 1 do
        if words[i] == "--manifest" then
            if manifest then
                return false
            end
            manifest = words[i + 1]
        end
    end
    if not manifest then
        return words[2] ~= "check" and words[2] ~= "install"
    end
    local folder = fs.dirname(manifest)
    local dir = fs.stat(folder)
    if
        not M.owned_quietly(fs.stat(manifest))
        or dir == nil
        or dir.kind ~= fs.Kind.DIR
        or dir.uid ~= 0
        or bit32.band(dir.mode, GROUP_OTHER_BITS) ~= 0
    then
        return false
    end
    local real = fs.realpath(folder)
    return ancestors_ok(folder, true) and (real == nil or ancestors_ok(real, false))
end

local function line_too_long(text: string): boolean
    local from = 1
    while from <= #text do
        local stop = text:find("\n", from, true)
        if not stop then
            return #text - from + 1 > MAX_LINE_BYTES
        end
        if stop - from > MAX_LINE_BYTES then
            return true
        end
        from = stop + 1
    end
    return false
end

local function read_manifest(fd: number, manifest: string): (string?, nil, Reason?, string?)
    local stat = fs.fstat(fd)
    if not stat then
        return nil, nil, Reason.OPEN, manifest
    end
    if stat.kind ~= fs.Kind.FILE then
        return nil, nil, Reason.NOT_REGULAR, manifest
    end
    if stat.uid ~= 0 or bit32.band(stat.mode, WRITABLE_BY_OTHERS) ~= 0 then
        return nil, nil, Reason.OWNERSHIP, manifest
    end
    if stat.size > MAX_BYTES then
        return nil, nil, Reason.TOO_LARGE, manifest
    end
    local text = fs.read_fd(fd, MAX_BYTES + 1)
    if not text then
        return nil, nil, Reason.OPEN, manifest
    end
    if #text > MAX_BYTES then
        return nil, nil, Reason.TOO_LARGE, manifest
    end
    if line_too_long(text) then
        return nil, nil, Reason.LONG_LINE, manifest
    end
    return text, nil, nil, nil
end

---Copy a manifest and the pins file beside it into one private root-owned folder after checking
---them.
---
---The folder is made with mode 0700, so no one else can write beside the copy. The caller removes
---the folder, which is the parent of the returned path.
---
---The project, `.dev` and every directory above must be owned by root, not a
---link and not writable by group or others, except that a sticky ancestor may
---be writable. The manifest is then opened once without following a link, and
---every later check and the read use that descriptor.
---@param root absolute path of the project
---@param manifest absolute path of `.dev/tools.tsv`
---@return the path of the manifest copy inside the private folder, nil when it was refused
---@return nil message always nil, which keeps the slot a lower layer's message would take
---@return why the manifest was refused, nil when the copy is made
---@return the manifest or the path that fails the check, or the copy, nil when none applies
function M.manifest_copy(root: string, manifest: string): (string?, nil, Reason?, string?)
    local chain_reason, chain_detail = check_chain(root, manifest)
    if chain_reason then
        return nil, nil, chain_reason, chain_detail
    end
    local fd = fs.open_nofollow(manifest)
    if not fd then
        return nil, nil, Reason.OPEN, manifest
    end
    local text, _, reason, detail = read_manifest(fd, manifest)
    fs.close(fd)
    if not text then
        return nil, nil, reason, detail
    end
    local pins_path = fs.dirname(manifest) .. "/" .. PINS_NAME
    local pins: string?
    if fs.stat(pins_path) then
        local pins_fd = fs.open_nofollow(pins_path)
        if not pins_fd then
            return nil, nil, Reason.OPEN, pins_path
        end
        pins, _, reason, detail = read_manifest(pins_fd, pins_path)
        fs.close(pins_fd)
        if not pins then
            return nil, nil, reason, detail
        end
    end
    local out, code = os.capture({ "mktemp", "-d", TEMP_TEMPLATE })
    local private = out:gsub("\n$", "")
    if code ~= 0 or private == "" then
        return nil, nil, Reason.TEMP, nil
    end
    local copy = private .. "/" .. MANIFEST_NAME
    if not fs.write(copy, text) or (pins and not fs.write(private .. "/" .. PINS_NAME, pins)) then
        fs.remove(private, { recursive = true })
        return nil, nil, Reason.WRITE, private
    end
    return copy, nil, nil, nil
end

return M
