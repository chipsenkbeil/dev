--!strict
local os = require("@dev/os")
local archive = require("@dev/archive")
local fs = require("@dev/fs")
local hash = require("@dev/hash")
local http = require("@dev/http")
local lib = require("@dev/pkg/lib")
local manifest = require("@dev/manifest")
local note = require("@dev/command").note
local dirs = require("@dev/dirs")

local stdout = os.stdout

local NO_PATH = "-"
local RECEIPTS_DIR = "dev/tools"
local SHA256_LENGTH = 64

export type Pin = {
    ---the tool's name
    name: string,
    ---the pinned version
    version: string,
    ---the lowercase checksum of the download
    sha256: string,
    ---the download address with `${version}` replaced
    url: string,
    ---the binary's path inside the archive, `-` for a bare binary
    path: string,
}

---The reasons a fetch refuses a pin.
export type Reason = "hash_failed" | "mismatch" | "no_file" | "download" | "extract"

type ReasonSet = {
    ---the checksum of a file could not be read
    HASH_FAILED: Reason,
    ---the download does not match the pin's checksum
    MISMATCH: Reason,
    ---the archive holds no file at the pin's path
    NO_FILE: Reason,
    ---the download failed
    DOWNLOAD: Reason,
    ---the archive could not be extracted
    EXTRACT: Reason,
}

local Reason: ReasonSet = {
    HASH_FAILED = "hash_failed",
    MISMATCH = "mismatch",
    NO_FILE = "no_file",
    DOWNLOAD = "download",
    EXTRACT = "extract",
}

---The folders a pin is downloaded and unpacked in.
export type Work = {
    ---the file the pin's download is written to
    download: string,
    ---the folder an archive is extracted into
    extract: string,
}

type Receipt = {
    ---the version that was installed
    version: string,
    ---the checksum of what was installed
    sha256: string,
}

type Job = {
    ---the tool
    row: lib.Row,
    ---the pin to install
    pin: Pin,
    ---where the binary goes
    dest: string,
    ---the folders to work in
    work: Work,
}

local M = { Reason = Reason }

type ArchiveFormat = "tar" | "tar.gz" | "zip"

---Archive formats by url suffix
local ARCHIVE_FORMATS: { { suffix: string, format: ArchiveFormat } } = {
    { suffix = ".tar.gz", format = "tar.gz" },
    { suffix = ".tgz", format = "tar.gz" },
    { suffix = ".zip", format = "zip" },
}
local XZ_SUFFIX = ".tar.xz"

local function ends_with(url: string, suffix: string): boolean
    return url:sub(-#suffix) == suffix
end

local function archive_format(url: string): ArchiveFormat?
    for _, known in ipairs(ARCHIVE_FORMATS) do
        if ends_with(url, known.suffix) then
            return known.format
        end
    end
    return nil
end

local function is_archive(url: string): boolean
    return archive_format(url) ~= nil or ends_with(url, XZ_SUFFIX)
end

local function bad_path(path: string): boolean
    return path:sub(1, 1) == "/"
        or path:sub(1, 1) == "-"
        or path:find("%.%.") ~= nil
        or path:find("[%c%s]") ~= nil
end

local VERSION_WORD = "^[A-Za-z0-9._+][A-Za-z0-9._+%-]*$"
local NAME_WORD = "^[A-Za-z0-9@._+][A-Za-z0-9@._+%-]*$"
local SHA256_WORD = "^%x+$"

---Report whether a pin url uses https, a local file, or plain http to a loopback host.
---@param url the pin's url
---@return whether the scheme and host are allowed
local function scheme_allowed(url: string): boolean
    if url:find("^https://") or url:find("^file:///") then
        return true
    end
    local authority = url:match("^http://([^/]+)")
    if not authority then
        return false
    end
    local host = authority:match("^(%[::1%]):?%d*$") or authority:match("^([^:]+):?%d*$")
    return host == "127.0.0.1" or host == "localhost" or host == "[::1]"
end

local function pin_of(fields: { string }, line: string): (Pin?, string?)
    local name, version, sha256, url, path = table.unpack(fields, 1, 5)
    if #fields ~= 5 then
        return nil, line .. ": a pin has name, version, sha256, url and path"
    elseif not name:find(NAME_WORD) then
        return nil, line .. ": bad name " .. name
    elseif not version:find(VERSION_WORD) then
        return nil, line .. ": bad version " .. version
    elseif #sha256 ~= SHA256_LENGTH or not sha256:find(SHA256_WORD) then
        return nil, line .. ": the sha256 of " .. name .. " is not 64 hex digits"
    end
    url = url:gsub("%${version}", (version:gsub("%%", "%%%%")))
    if not url:find("^%S+$") or not scheme_allowed(url) or url:find("[%c\"'`$\\]") then
        return nil, line .. ": the url of " .. name .. " must be https or file:// and a plain word"
    elseif path ~= NO_PATH and bad_path(path) then
        return nil, line .. ": bad archive path " .. path
    elseif is_archive(url) == (path == NO_PATH) then
        return nil,
            line .. ": " .. name .. " needs a path in the archive exactly when its url is one"
    end
    return { name = name, version = version, sha256 = sha256:lower(), url = url, path = path }, nil
end

---Read a pins file.
---
---Columns split like the manifest's: the first row that is not a comment is the header, then
---one row per pin with name, version, sha256, url and the binary's path in the archive.
---@param path the pins file
---@return the pins by name, nil when the file is unusable
---@return what is wrong, naming the file, nil when the pins were read
function M.read(path: string): ({ [string]: Pin }?, string?)
    local text, why = fs.read(path)
    if not text then
        return nil, path .. ": " .. tostring(why)
    end
    local rows, reason = manifest.parse(text)
    if not rows then
        return nil, `{path}: {reason}`
    end
    local pins: { [string]: Pin } = {}
    for i, row in ipairs(rows) do
        local pin, err = pin_of(row.fields, path .. " row " .. i)
        if not pin then
            return nil, err
        elseif pins[pin.name] then
            return nil, path .. ": two pins named " .. pin.name
        end
        pins[pin.name] = pin
    end
    return pins, nil
end

local function bin_dir(): string?
    local dir = os.getenv("DEV_TOOLS_BIN")
    if dir and dir ~= "" then
        return dir
    end
    local home = os.getenv("HOME")
    if home and home ~= "" then
        return fs.join(home, ".local", "bin")
    end
    return nil
end

local function target_name(row: lib.Row): string
    return row.binary ~= NO_PATH and fs.basename(row.binary) or row.package
end

local function receipt_path(pin: Pin): string
    return fs.join(dirs.state(), RECEIPTS_DIR, pin.name)
end

local function read_receipt(pin: Pin): Receipt?
    local text = fs.read(receipt_path(pin))
    local name, version, sha256 = (text or ""):match("^(%S+) (%S+) (%x+)\n$")
    if name == pin.name and version and sha256 then
        return { version = version, sha256 = sha256:lower() }
    end
    return nil
end

local function write_receipt(pin: Pin): (boolean?, string?)
    local path = receipt_path(pin)
    local made, why = fs.mkdir(fs.dirname(path), { parents = true })
    if not made then
        return nil, why
    end
    return fs.write(path, `{pin.name} {pin.version} {pin.sha256}\n`, { atomic = true })
end

local function same_file(a: string, b: string): boolean
    local real = fs.realpath(a)
    return real ~= nil and real == fs.realpath(b)
end

local function matches(pin: Pin, receipt: Receipt?): boolean
    return receipt ~= nil and receipt.version == pin.version and receipt.sha256 == pin.sha256
end

local function sha256_of(file: string): (string?, nil, Reason?, string?)
    local sum = hash.sha256_file(file)
    if not sum or #sum ~= SHA256_LENGTH then
        return nil, nil, Reason.HASH_FAILED, file
    end
    return sum:lower(), nil, nil, nil
end

local CONNECT_TIMEOUT_SECONDS = 15
local MAX_TIME_SECONDS = 600

local function download(pin: Pin, file: string): boolean
    local reply = http.download({
        url = pin.url,
        path = file,
        timeout = MAX_TIME_SECONDS,
        connect_timeout = CONNECT_TIMEOUT_SECONDS,
    })
    return reply ~= nil and reply.status >= 200 and reply.status < 300
end

local function unpack_archive(pin: Pin, file: string, dir: string): (boolean, string?)
    local format = archive_format(pin.url)
    local source = file
    if not format then
        source = file .. ".tar"
        if os.run({ "xz", "-dc", file }, { stdout = source }) ~= 0 then
            return false, `the xz tool could not unpack {file}`
        end
    end
    local done, why = archive.extract(source, dir, { format = format or "tar" })
    return done == true, why
end

local function install_command(source: string, target: string): { string }
    return { "install", "-m", "755", source, target }
end

local PLAN_DOWNLOAD, PLAN_EXTRACT = "<download>", "<extract>"

local function plan(pin: Pin): ({ string }, string)
    local lines = { "download " .. pin.url .. " to " .. PLAN_DOWNLOAD }
    lines[#lines + 1] = "sha256 " .. PLAN_DOWNLOAD .. "  (expect " .. pin.sha256 .. ")"
    local source = PLAN_DOWNLOAD
    if is_archive(pin.url) then
        lines[#lines + 1] = `extract {PLAN_DOWNLOAD} into {PLAN_EXTRACT}`
        source = PLAN_EXTRACT .. "/" .. pin.path
    end
    return lines, source
end

local function dry_run(row: lib.Row, pin: Pin, dest: string): number
    local lines, source = plan(pin)
    lines[#lines + 1] = lib.line(install_command(source, dest))
    return lib.dry_run(row, lines)
end

local function inside(real: string, dir: string): boolean
    return real:sub(1, #dir + 1) == dir .. "/"
end

local function locate(pin: Pin, work: Work): (string?, nil, Reason?, string?)
    if pin.path == NO_PATH then
        return work.download, nil, nil, nil
    end
    local source = fs.join(work.extract, pin.path)
    local real = fs.realpath(source)
    local root = fs.realpath(work.extract)
    if not real or not root or not inside(real, root) or not fs.is_file(real) then
        return nil, nil, Reason.NO_FILE, pin.path
    end
    return real, nil, nil, nil
end

local function place(source: string, dest: string, opts: lib.CommandOpts?): boolean
    local staged = fs.join(fs.dirname(dest), "." .. fs.basename(dest) .. ".new")
    local ok = lib.run(install_command(source, staged), opts) == 0
        and lib.run({ "mv", "-f", staged, dest }, opts) == 0
    if not ok then
        fs.remove(staged)
    end
    return ok
end

local function fail(row: lib.Row, message: string): number
    note("  ! " .. row.name .. ": " .. message)
    return 1
end

local function verify(pin: Pin, file: string): (boolean?, nil, Reason?, string?)
    local actual, _, reason, detail = sha256_of(file)
    if not actual then
        fs.remove(file)
        return nil, nil, reason, detail
    elseif actual ~= pin.sha256 then
        fs.remove(file)
        return nil, nil, Reason.MISMATCH, actual
    end
    return true, nil, nil, nil
end

local function unpack_pin(pin: Pin, work: Work): (string?, nil, Reason?, string?)
    if not download(pin, work.download) then
        return nil, nil, Reason.DOWNLOAD, pin.url
    end
    local verified, _, reason, detail = verify(pin, work.download)
    if not verified then
        return nil, nil, reason, detail
    end
    if is_archive(pin.url) then
        fs.mkdir(work.extract, { parents = true })
        local extracted, why = unpack_archive(pin, work.download, work.extract)
        if not extracted then
            note(`  ! Could not unpack {pin.url}: {why}.`)
            return nil, nil, Reason.EXTRACT, pin.url
        end
    end
    return locate(pin, work)
end

---The sentence writers by reason
local REFUSALS: { [string]: (pin: Pin, detail: string) -> string } = {
    [Reason.HASH_FAILED] = function(_: Pin, file: string): string
        return "Could not read the sha256 of " .. file .. "."
    end,
    [Reason.MISMATCH] = function(pin: Pin, actual: string): string
        return "The sha256 of "
            .. pin.url
            .. " does not match the pin. Expected "
            .. pin.sha256
            .. ", got "
            .. actual
            .. "."
    end,
    [Reason.NO_FILE] = function(_: Pin, path: string): string
        return "The archive holds no file " .. path .. "."
    end,
    [Reason.DOWNLOAD] = function(_: Pin, url: string): string
        return "Failed to download " .. url .. "."
    end,
    [Reason.EXTRACT] = function(_: Pin, url: string): string
        return "Failed to extract " .. url .. "."
    end,
}

---Write the sentence for a reason that `fetch` returned.
---@param pin the pin that was fetched
---@param reason why the fetch refused
---@param detail the url, file or path the reason names, or the actual sum on a mismatch
---@return what to print for a person
function M.refusal(pin: Pin, reason: Reason?, detail: string?): string
    if not reason or not detail then
        error("A refusal needs the reason and the detail that fetch returned.")
    end
    return REFUSALS[reason](pin, detail)
end

local function steps(job: Job, opts: lib.CommandOpts?): number
    local row, pin, dest, work = job.row, job.pin, job.dest, job.work
    local source, _, reason, detail = unpack_pin(pin, work)
    if not source then
        return fail(row, M.refusal(pin, reason, detail))
    end
    local made, why = fs.mkdir(fs.dirname(dest), { parents = true })
    if not made then
        return fail(row, why or "Cannot make " .. fs.dirname(dest) .. ".")
    elseif not place(source, dest, opts) then
        return fail(row, "Failed to copy the binary to " .. dest .. ".")
    end
    local recorded, receipt_why = write_receipt(pin)
    if not recorded then
        return fail(row, `Cannot record the install of {pin.name}. {tostring(receipt_why)}.`)
    end
    return 0
end

local function download_and_install(
    row: lib.Row,
    pin: Pin,
    dest: string,
    opts: lib.CommandOpts?
): number
    local dir, why, reason = fs.mktemp({ prefix = "release", dir = true })
    if not dir then
        if reason == fs.Reason.TEMP then
            why = "Cannot make a temporary directory."
        end
        return fail(row, why or "Cannot make a temporary directory.")
    end
    local work: Work = { download = fs.join(dir, "download"), extract = fs.join(dir, "extract") }
    local code = steps({ row = row, pin = pin, dest = dest, work = work }, opts)
    os.run({ "chmod", "-R", "u+rwX", dir }, { stdout = "null", stderr = "null" })
    fs.remove(dir, { recursive = true })
    return code
end

---Download a pin, check its sha256 and unpack it, without installing anything.
---
---The checksum is verified before anything is extracted, and a mismatch removes the download.
---@param pin the pinned asset
---@param dir an existing directory to work in
---@return the real path of the pin's file in the unpacked archive or bare download, nil on failure
---@return always nil, which keeps the slot a lower layer's message would take
---@return why it failed, for `refusal`, nil when the fetch worked
---@return the url, file or path the reason names, or the actual sum on a mismatch, nil on success
function M.fetch(pin: Pin, dir: string): (string?, nil, Reason?, string?)
    return unpack_pin(
        pin,
        { download = fs.join(dir, "download"), extract = fs.join(dir, "extract") }
    )
end

---List the commands `fetch` would run, as the text a dry run prints.
---@param pin the pinned asset
---@return the download, checksum and unpack commands
---@return where the pin's file would be, under `<extract>`
M.plan = plan

local function drift(row: lib.Row, pin: Pin, dir: string): string?
    local dest = fs.join(dir, target_name(row))
    local found = lib.on_path(row.binary)
    if (found and not same_file(found, dest)) or not fs.is_exec(dest) then
        return nil
    end
    local receipt = read_receipt(pin)
    if matches(pin, receipt) then
        return nil
    end
    local installed = if receipt then `installed {receipt.version}` else "no receipt"
    return `({installed}, pinned {pin.version})`
end

---Print whether a release tool is present, as a line starting `[x]`, `[!]` or `[ ]`.
---
---A tool on PATH counts, and so does one in the bin directory when that is not on PATH. A tool in
---the bin directory whose receipt names another version or sum than the pin prints `[!]`, with
---the installed and pinned versions, and the code is 1.
---@param row the tool, with the pin's name as its package
---@param opts the pins file
---@return 0 when present and current
function M.check(row: lib.Row, opts: { releases: string }?): number
    local dir = bin_dir()
    local pins = if dir and opts then (M.read(opts.releases)) else nil
    local pin = if pins then pins[row.package] else nil
    local why = if dir and pin then drift(row, pin, dir) else nil
    if why then
        stdout:write("[!] ", row.name, "\t", why, "\n")
        return 1
    end
    return lib.report(row, {
        registered = function(): boolean
            return false
        end,
        elsewhere = function(): string?
            local bin = bin_dir()
            if not bin then
                return nil
            end
            local path = fs.join(bin, target_name(row))
            return if fs.is_exec(path) then path else nil
        end,
    })
end

---Install a pinned release asset into the bin directory unless the tool is current or on PATH.
---
---A receipt under the dev state folder records the version and sha256 of each install. A tool in
---the bin directory without a receipt for the pin is replaced.
---
---The bin directory is `DEV_TOOLS_BIN`, else `~/.local/bin`. The download is checked against the
---pin's sha256 before anything is extracted, a mismatch removes it and the bin directory is
---untouched, and an archive is chosen by the url's suffix. Every word reaches a command as one
---argument.
---@param row the tool, with the pin's name as its package
---@param opts the flags and the pins file
---@return 0 on success
function M.install(row: lib.Row, opts: lib.InstallOpts): number
    local dir = bin_dir()
    if not dir then
        return fail(row, "No bin directory. Set DEV_TOOLS_BIN or HOME.")
    end
    local dest = fs.join(dir, target_name(row))
    if fs.is_dir(dest) then
        return fail(row, "A directory sits at " .. dest .. ".")
    end
    local found = if opts.force then nil else lib.on_path(row.binary)
    if found and not same_file(found, dest) then
        return lib.skip(row, `already on PATH at {found}, outside {dir}`)
    end
    local pins, err = M.read(opts.releases)
    if not pins then
        return fail(row, err or "The pins file is unusable.")
    end
    local pin = pins[row.package]
    if not pin then
        return fail(row, "No pin named " .. row.package .. " in " .. opts.releases .. ".")
    end
    if not opts.force and fs.is_exec(dest) and matches(pin, read_receipt(pin)) then
        return lib.skip(row, "already installed in " .. dir)
    end
    if opts.dry_run then
        return dry_run(row, pin, dest)
    end
    stdout:write("  + installing ", row.name, " (release ", pin.version, ")...\n")
    return download_and_install(row, pin, dest, opts)
end

return M
