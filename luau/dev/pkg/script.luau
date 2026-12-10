--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")
local http = require("@dev/http")
local lib = require("@dev/pkg/lib")
local note = require("@dev/command").note
local runtime = require("@dev/runtime")

local stdout = os.stdout

local LUA_SUFFIX = "%.luau?$"
local URL = "^https?://"
local FILE_URL = "^file:///"
local DOWNLOAD_SECONDS = 300

local M = {}

export type Cell = {
    ---the script's path or URL
    source: string,
    ---the arguments after it
    args: { string },
}

local function split(package: string): Cell
    local source = package:match("^[^ ]*") or ""
    local args: { string } = {}
    for word in package:sub(#source + 2):gmatch("[^ \t\n]+") do
        args[#args + 1] = word
    end
    return { source = source, args = args }
end

---Pick the words that run a script, ahead of its path.
---
---A `.lua` or `.luau` source runs under dev's own `-l`, and any other source under bash.
---@param cell the script's source and arguments
---@return the words ahead of the script's path
---@return the same words as a dry run prints them
local function runner(cell: Cell): ({ string }, string)
    if cell.source:find(LUA_SUFFIX) then
        return { runtime.exe, "-l" }, "dev -l"
    end
    return { "bash" }, "bash"
end

---Build the environment a script runs in.
---@param opts the flags, whose `releases` the script reads
---@param run whether the script is told to reinstall
---@return the variables the script gets
local function script_env(
    opts: { releases: string },
    run: { force: boolean }
): { [string]: string | number }
    return { PKG_FORCE = run.force and "1" or "0", PKG_RELEASES = opts.releases }
end

local function tail(cell: Cell): string
    return #cell.args > 0 and " " .. table.concat(cell.args, " ") or ""
end

local function command(exec: { string }, path: string, cell: Cell): { string }
    local argv: { string } = {}
    for _, word in ipairs(exec) do
        argv[#argv + 1] = word
    end
    argv[#argv + 1] = path
    for _, arg in ipairs(cell.args) do
        argv[#argv + 1] = arg
    end
    return argv
end

---Run a script row's script with `--check` and say whether it exits 0.
---
---It runs with no input and no output.
---@param package the cell's script path and arguments
---@param opts the flags
---@return whether the script exited 0
function M.probe(package: string, opts: { releases: string }): boolean
    local cell = split(package)
    local argv = command(runner(cell), cell.source, cell)
    argv[#argv + 1] = "--check"
    return os.run(argv, {
        env = script_env(opts, { force = false }),
        stdin = "null",
        stdout = "null",
        stderr = "null",
    }) == 0
end

local function install_remote(row: lib.Row, opts: lib.InstallOpts, cell: Cell): number
    local exec, shown = runner(cell)
    local suffix = cell.source:find(LUA_SUFFIX) and "lua" or "sh"
    local target = "/tmp/" .. row.name .. "-install." .. suffix
    if opts.dry_run then
        return lib.dry_run(row, {
            "download "
                .. cell.source
                .. " to "
                .. target
                .. " && "
                .. shown
                .. " "
                .. target
                .. tail(cell),
        })
    end
    stdout:write("  + installing ", row.name, " (script: ", cell.source, ")...\n")
    local tmp = fs.mktemp()
    if not tmp then
        return 1
    end
    local reply = http.download({ url = cell.source, path = tmp, timeout = DOWNLOAD_SECONDS })
    if not reply or reply.status < 200 or reply.status >= 300 then
        note("  ! " .. row.name .. ": failed to download " .. cell.source)
        fs.remove(tmp)
        return 1
    end
    local code = lib.run(command(exec, tmp, cell), {
        log_file = opts.log_file,
        env = script_env(opts, { force = opts.force }),
    })
    fs.remove(tmp)
    return code
end

---Run a `script:` cell's script unless its binary is on PATH.
---
---A URL is downloaded to a temp file first, never piped to a shell. The arguments split on blanks
---and are never glob-expanded.
---@param row the tool, with the source and arguments as its package
---@param opts the flags
---@return 0 on success
function M.install(row: lib.Row, opts: lib.InstallOpts): number
    if not opts.force and lib.skip_on_path(row) then
        return 0
    end
    local cell = split(row.package)
    if cell.source:find(URL) or cell.source:find(FILE_URL) then
        return install_remote(row, opts, cell)
    end
    local exec, shown = runner(cell)
    if opts.dry_run then
        return lib.dry_run(row, { shown .. " " .. cell.source .. tail(cell) })
    end
    stdout:write("  + installing ", row.name, " (script: ", cell.source, ")...\n")
    return lib.run(command(exec, cell.source, cell), {
        log_file = opts.log_file,
        env = script_env(opts, { force = opts.force }),
    })
end

return M
