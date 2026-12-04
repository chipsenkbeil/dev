--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local project = require("@dev/project")
local runtime = require("@dev/runtime")

local M = {}

type Fake = {
    ---exit status
    code: number?,
    ---text written to standard output
    out: string?,
    ---text written to standard error
    err: string?,
}

type CommandOpts = {
    ---more environment variables
    env: { [string]: string },
}

---Make a temporary directory for one test.
---@return string dir the new directory
function M.tempdir()
    return assert(fs.mktemp({ prefix = "test", dir = true }))
end

---Make a temporary project tree for one test, holding the project's `.luaurc`.
---
---The file is a copy of the `.luaurc` at dev's project root, so `@lib` requires resolve in the
---tree. When the root has none, the file holds the `lib` alias for `.dev/lib`.
---@param opts `dir` names an existing directory to lay the file into
---@return the directory holding the file
function M.project(opts: { dir: string? }?)
    local given = opts and opts.dir
    if given then
        assert(fs.is_dir(given), `No such directory: {given}.`)
    end
    local dir = given or M.tempdir()
    local text = fs.read(project.root() .. "/.luaurc") or '{ "aliases": { "lib": "./.dev/lib" } }\n'
    assert(fs.write(dir .. "/.luaurc", text))
    return dir
end

---Put an executable named `name` in `root/bin`.
---
---The command prints `out` and `err`, appends its arguments as one line to
---`root/bin/<name>.log` and exits with `code`.
---@param root string project directory
---@param name string command name
---@param spec Fake? what the command prints and returns, `code` 0 and empty text when nil
function M.fake(root: string, name: string, spec: Fake?)
    local fields = { code = 0, out = "", err = "" }
    for key, value in pairs(spec or {}) do
        fields[key] = value
    end
    local bin = root .. "/bin"
    assert(fs.mkdir(bin, { parents = true }))
    local path = bin .. "/" .. name
    local script = table.concat({
        "#!/bin/sh",
        "printf '%s\\n' \"$*\" >> " .. dev_os.quote(path .. ".log"),
        "printf '%s' " .. dev_os.quote(fields.out),
        "printf '%s' " .. dev_os.quote(fields.err) .. " >&2",
        "exit " .. tostring(fields.code),
        "",
    }, "\n")
    assert(fs.write(path, script))
    assert(dev_os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

---List the argument lines a fake command logged.
---@param root string project directory
---@param name string command name
---@return string[] lines one line per call, in call order
function M.calls(root, name)
    local text = fs.read(root .. "/bin/" .. name .. ".log") or ""
    local lines = {}
    for line in text:gmatch("[^\n]*\n") do
        lines[#lines + 1] = line:sub(1, -2)
    end
    return lines
end

---Run dev in `root` with `root/bin` first on PATH.
---@param root string project directory
---@param words string[] command line after `dev`
---@param opts CommandOpts? more environment, none when nil
---@return string out standard output
---@return code dev's exit code
---@return string err standard error alone
function M.command(root: string, words: { string }, opts: CommandOpts?): (string, number, string)
    opts = opts or { env = {} }
    local argv = { runtime.exe }
    for _, word in ipairs(words) do
        argv[#argv + 1] = word
    end
    local env = { PATH = root .. "/bin:" .. dev_os.getenv("PATH") }
    for name, value in pairs(opts.env) do
        env[name] = value
    end
    local errfile = assert(fs.mktemp({ prefix = "stderr" }))
    local out, code = dev_os.capture(argv, { cwd = root, env = env, stderr = errfile })
    local err = fs.read(errfile) or ""
    fs.remove(errfile)
    return out, code, err
end

return M
