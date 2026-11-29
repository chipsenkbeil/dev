--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local hash = require("@dev/hash")
local http = require("@dev/http")
local lib = require("@dev/pkg/lib")
local manifest = require("@dev/manifest")
local note = require("@dev/command").note
local xdg = require("@dev/xdg")

local stdout = dev_os.stdout

local NO_PATH = "-"
local RECEIPTS_DIR = "dev/tools"
local SHA256_LENGTH = 64

---@class dev.pkg.release.Pin
---@field name string the tool's name
---@field version string the pinned version
---@field sha256 string the lowercase checksum of the download
---@field url string the download address with `${version}` replaced
---@field path string the binary's path inside the archive, `-` for a bare binary

---The reasons a fetch refuses a pin
---@enum dev.pkg.release.Reason
local Reason = {
    HASH_FAILED = "hash_failed",
    MISMATCH = "mismatch",
    NO_FILE = "no_file",
    DOWNLOAD = "download",
    EXTRACT = "extract",
}

---@class dev.pkg.release
---@field Reason table<string, dev.pkg.release.Reason> the reasons `fetch` names
local M = { Reason = Reason }

local ARCHIVES = {
    { suffix = ".tar.gz", flags = "-xzf" },
    { suffix = ".tgz", flags = "-xzf" },
    { suffix = ".tar.xz", flags = "-xJf" },
}
local ZIP_SUFFIX = ".zip"

local function archive_flags(url)
    for _, archive in ipairs(ARCHIVES) do
        if url:sub(-#archive.suffix) == archive.suffix then
            return archive.flags
        end
    end
end

local function is_zip(url)
    return url:sub(-#ZIP_SUFFIX) == ZIP_SUFFIX
end

local function is_archive(url)
    return archive_flags(url) ~= nil or is_zip(url)
end

local function bad_path(path)
    return path:sub(1, 1) == "/"
        or path:sub(1, 1) == "-"
        or path:find("%.%.") ~= nil
        or path:find("[%c%s]") ~= nil
end

local VERSION_WORD = "^[A-Za-z0-9._+][A-Za-z0-9._+%-]*$"
local NAME_WORD = "^[A-Za-z0-9@._+][A-Za-z0-9@._+%-]*$"
local SHA256_WORD = "^%x+$"

---Report whether a pin url uses https, a local file, or plain http to a loopback host.
---@param url string the pin's url
---@return boolean allowed whether the scheme and host are allowed
local function scheme_allowed(url)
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

local function pin_of(fields, line)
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
    return { name = name, version = version, sha256 = sha256:lower(), url = url, path = path }
end

---Read a pins file.
---
---Columns split like the manifest's: the first row that is not a comment is the header, then
---one row per pin with name, version, sha256, url and the binary's path in the archive.
---@param path string the pins file
---@return table<string, dev.pkg.release.Pin>? pins the pins by name, nil when the file is unusable
---@return string? err what is wrong, naming the file
function M.read(path)
    local text, why = fs.read(path)
    if not text then
        return nil, path .. ": " .. tostring(why)
    end
    local rows = manifest.parse(text)
    local pins = {}
    for i, row in ipairs(rows) do
        local pin, err = pin_of(row.fields, path .. " row " .. i)
        if not pin then
            return nil, err
        elseif pins[pin.name] then
            return nil, path .. ": two pins named " .. pin.name
        end
        pins[pin.name] = pin
    end
    return pins
end

local function bin_dir()
    local dir = dev_os.getenv("DEV_TOOLS_BIN")
    if dir and dir ~= "" then
        return dir
    end
    local home = dev_os.getenv("HOME")
    if home and home ~= "" then
        return fs.join(home, ".local", "bin")
    end
end

local function target_name(row)
    return row.binary ~= NO_PATH and fs.basename(row.binary) or row.package
end

local function receipt_path(pin)
    return fs.join(xdg.state_home(), RECEIPTS_DIR, pin.name)
end

local function read_receipt(pin)
    local text = fs.read(receipt_path(pin))
    local name, version, sha256 = (text or ""):match("^(%S+) (%S+) (%x+)\n$")
    if name == pin.name then
        return { version = version, sha256 = sha256:lower() }
    end
end

local function write_receipt(pin)
    local path = receipt_path(pin)
    local made, why = fs.mkdir(fs.dirname(path), { parents = true })
    if not made then
        return nil, why
    end
    return fs.write(path, `{pin.name} {pin.version} {pin.sha256}\n`, { atomic = true })
end

local function same_file(a, b)
    local real = fs.realpath(a)
    return real ~= nil and real == fs.realpath(b)
end

local function matches(pin, receipt)
    return receipt ~= nil and receipt.version == pin.version and receipt.sha256 == pin.sha256
end

local function sha256_of(file)
    local sum = hash.sha256_file(file)
    if not sum or #sum ~= SHA256_LENGTH then
        return nil, nil, Reason.HASH_FAILED, file
    end
    return sum:lower()
end

local CONNECT_TIMEOUT_SECONDS = 15
local MAX_TIME_SECONDS = 600

local function download(pin, file)
    local reply = http.download({
        url = pin.url,
        path = file,
        timeout = MAX_TIME_SECONDS,
        connect_timeout = CONNECT_TIMEOUT_SECONDS,
    })
    return reply ~= nil and reply.status >= 200 and reply.status < 300
end

local function extract_command(pin, file, dir)
    local flags = archive_flags(pin.url)
    if flags then
        return { "tar", flags, file, "-C", dir }
    elseif is_zip(pin.url) then
        return { "unzip", "-q", "-o", file, "-d", dir }
    end
end

local function install_command(source, target)
    return { "install", "-m", "755", source, target }
end

local PLAN_DOWNLOAD, PLAN_EXTRACT = "<download>", "<extract>"

local function plan(pin)
    local lines = { "download " .. pin.url .. " to " .. PLAN_DOWNLOAD }
    lines[#lines + 1] = "sha256 " .. PLAN_DOWNLOAD .. "  (expect " .. pin.sha256 .. ")"
    local source = PLAN_DOWNLOAD
    if is_archive(pin.url) then
        lines[#lines + 1] = lib.line(extract_command(pin, PLAN_DOWNLOAD, PLAN_EXTRACT))
        source = PLAN_EXTRACT .. "/" .. pin.path
    end
    return lines, source
end

local function dry_run(row, pin, dest)
    local lines, source = plan(pin)
    lines[#lines + 1] = lib.line(install_command(source, dest))
    return lib.dry_run(row, lines)
end

local function inside(real, dir)
    return real:sub(1, #dir + 1) == dir .. "/"
end

local function locate(pin, work)
    if pin.path == NO_PATH then
        return work.download
    end
    local source = fs.join(work.extract, pin.path)
    local real = fs.realpath(source)
    local root = fs.realpath(work.extract)
    if not real or not root or not inside(real, root) or not fs.is_file(real) then
        return nil, nil, Reason.NO_FILE, pin.path
    end
    return real
end

local function place(source, dest, opts)
    local staged = fs.join(fs.dirname(dest), "." .. fs.basename(dest) .. ".new")
    local ok = lib.run(install_command(source, staged), opts) == 0
        and lib.run({ "mv", "-f", staged, dest }, opts) == 0
    if not ok then
        fs.remove(staged)
    end
    return ok
end

local function fail(row, message)
    note("  ! " .. row.name .. ": " .. message)
    return 1
end

local function verify(pin, file)
    local actual, _, reason, detail = sha256_of(file)
    if not actual then
        fs.remove(file)
        return nil, nil, reason, detail
    elseif actual ~= pin.sha256 then
        fs.remove(file)
        return nil, nil, Reason.MISMATCH, actual
    end
    return true
end

local function unpack_pin(pin, work, opts)
    if not download(pin, work.download) then
        return nil, nil, Reason.DOWNLOAD, pin.url
    end
    local verified, _, reason, detail = verify(pin, work.download)
    if not verified then
        return nil, nil, reason, detail
    end
    if is_archive(pin.url) then
        fs.mkdir(work.extract, { parents = true })
        if lib.run(extract_command(pin, work.download, work.extract), opts) ~= 0 then
            return nil, nil, Reason.EXTRACT, pin.url
        end
    end
    return locate(pin, work)
end

---The sentence writers by reason
local REFUSALS = {
    [Reason.HASH_FAILED] = function(_, file)
        return "Could not read the sha256 of " .. file .. "."
    end,
    [Reason.MISMATCH] = function(pin, actual)
        return "The sha256 of "
            .. pin.url
            .. " does not match the pin. Expected "
            .. pin.sha256
            .. ", got "
            .. actual
            .. "."
    end,
    [Reason.NO_FILE] = function(_, path)
        return "The archive holds no file " .. path .. "."
    end,
    [Reason.DOWNLOAD] = function(_, url)
        return "Failed to download " .. url .. "."
    end,
    [Reason.EXTRACT] = function(_, url)
        return "Failed to extract " .. url .. "."
    end,
}

---Write the sentence for a reason that `fetch` returned.
---@param pin dev.pkg.release.Pin the pin that was fetched
---@param reason dev.pkg.release.Reason why the fetch refused
---@param detail string? the url, file or path the reason names, or the actual sum on a mismatch
---@return string sentence what to print for a person
function M.refusal(pin, reason, detail)
    return REFUSALS[reason](pin, detail)
end

local function steps(job, opts)
    local row, pin, dest, work = job.row, job.pin, job.dest, job.work
    local source, _, reason, detail = unpack_pin(pin, work, opts)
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

local function download_and_install(row, pin, dest, opts)
    local dir, why, reason = fs.mktemp({ prefix = "release", dir = true })
    if not dir then
        if reason == fs.Reason.TEMP then
            why = "Cannot make a temporary directory."
        end
        return fail(row, why)
    end
    local work = { download = fs.join(dir, "download"), extract = fs.join(dir, "extract") }
    local code = steps({ row = row, pin = pin, dest = dest, work = work }, opts)
    dev_os.run({ "chmod", "-R", "u+rwX", dir }, { stdout = "null", stderr = "null" })
    fs.remove(dir, { recursive = true })
    return code
end

---Download a pin, check its sha256 and unpack it, without installing anything.
---
---The checksum is verified before anything is extracted, and a mismatch removes the download.
---@param pin dev.pkg.release.Pin the pinned asset
---@param dir string an existing directory to work in
---@param opts { log_file: string? }? where the commands' output goes
---@return string? path the real path of the pin's file inside the unpacked archive, or of the bare download
---@return nil message always nil, which keeps the slot a lower layer's message would take
---@return dev.pkg.release.Reason? reason why it failed, for `refusal`
---@return string? detail the url, file or path the reason names, or the actual sum on a mismatch
function M.fetch(pin, dir, opts)
    return unpack_pin(
        pin,
        { download = fs.join(dir, "download"), extract = fs.join(dir, "extract") },
        opts
    )
end

---List the commands `fetch` would run, as the text a dry run prints.
---@param pin dev.pkg.release.Pin the pinned asset
---@return string[] lines the download, checksum and unpack commands
---@return string path where the pin's file would be, under `<extract>`
M.plan = plan

local function drift(row, pin, dir)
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
---@param row dev.pkg.Row the tool, with the pin's name as its package
---@param opts the pins file
---@return code 0 when present and current
function M.check(row, opts)
    local dir = bin_dir()
    local pins = dir and opts and M.read(opts.releases)
    local pin = pins and pins[row.package]
    local why = pin and drift(row, pin, dir)
    if why then
        stdout:write("[!] ", row.name, "\t", why, "\n")
        return 1
    end
    return lib.report(row, {
        registered = function()
            return false
        end,
        elsewhere = function()
            local dir = bin_dir()
            local path = dir and fs.join(dir, target_name(row))
            return path and fs.is_exec(path) and path or nil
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
---@param row dev.pkg.Row the tool, with the pin's name as its package
---@param opts dev.pkg.driver.install.Opts the flags and the pins file
---@return integer code 0 on success
function M.install(row, opts)
    local dir = bin_dir()
    if not dir then
        return fail(row, "No bin directory. Set DEV_TOOLS_BIN or HOME.")
    end
    local dest = fs.join(dir, target_name(row))
    if fs.is_dir(dest) then
        return fail(row, "A directory sits at " .. dest .. ".")
    end
    local found = not opts.force and lib.on_path(row.binary)
    if found and not same_file(found, dest) then
        return lib.skip(row, `already on PATH at {found}, outside {dir}`)
    end
    local pins, err = M.read(opts.releases)
    if not pins then
        return fail(row, err)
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
