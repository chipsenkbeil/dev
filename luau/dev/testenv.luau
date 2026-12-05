--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local project = require("@dev/project")
local runtime = require("@dev/runtime")

local M = {}

type Fake = {
    ---exit status
    code: (number | { number })?,
    ---text written to standard output
    out: (string | { string })?,
    ---text written to standard error
    err: (string | { string })?,
}

type CommandOpts = {
    ---more environment variables
    env: { [string]: string }?,
    ---text for dev's standard input, or `{ file = path }` for a file to read
    stdin: (string | { file: string })?,
    ---variable names to remove from the environment
    unset: { string }?,
    ---start from an empty environment plus PATH, in place of dev's own
    clean_env: boolean?,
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

local function answer(value, render: (any) -> string): { string }
    if type(value) ~= "table" then
        return { render(value) }
    end
    assert(#value > 0, "A fake answer list needs at least one entry.")
    local lines = { 'case "$n" in' }
    for i, entry in ipairs(value) do
        local label = i < #value and tostring(i) or "*"
        lines[#lines + 1] = `{label}) {render(entry)};;`
    end
    lines[#lines + 1] = "esac"
    return lines
end

---Put an executable named `name` in `root/bin`.
---
---The command prints `out` and `err`, appends its arguments as one line to
---`root/bin/<name>.log` and exits with `code`. Each of the three also takes a list: the
---Nth call uses the Nth entry and the last entry repeats.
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
    local log = dev_os.quote(path .. ".log")
    local lines = {
        "#!/bin/sh",
        "printf '%s\\n' \"$*\" >> " .. log,
        `n=$(( $(wc -l < {log}) ))`,
    }
    local parts = {
        answer(fields.out, function(text)
            return "printf '%s' " .. dev_os.quote(text)
        end),
        answer(fields.err, function(text)
            return `printf '%s' {dev_os.quote(text)} >&2`
        end),
        answer(fields.code, function(code)
            return "exit " .. tostring(code)
        end),
    }
    for _, part in ipairs(parts) do
        for _, line in ipairs(part) do
            lines[#lines + 1] = line
        end
    end
    lines[#lines + 1] = ""
    local script = table.concat(lines, "\n")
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
---
---With `clean_env`, dev sees only PATH and `env`, and every other variable in dev's own
---environment and in `dev_os.defaults.env` is removed. `unset` removes more names.
---@param opts `env`, `stdin`, `unset` and `clean_env`, all optional
---@return string out standard output
---@return code dev's exit code
---@return string err standard error alone
function M.command(root: string, words: { string }, opts: CommandOpts?): (string, number, string)
    opts = opts or {}
    local argv = { runtime.exe }
    for _, word in ipairs(words) do
        argv[#argv + 1] = word
    end
    local env = { PATH = root .. "/bin:" .. dev_os.getenv("PATH") }
    for name, value in pairs(opts.env or {}) do
        env[name] = value
    end
    local unset = {}
    for _, name in ipairs(opts.unset or {}) do
        unset[#unset + 1] = name
    end
    if opts.clean_env then
        local names = {}
        for name in pairs(dev_os.vars()) do
            names[name] = true
        end
        for name in pairs(dev_os.defaults.env) do
            names[name] = true
        end
        for name in pairs(names) do
            if env[name] == nil then
                unset[#unset + 1] = name
            end
        end
    end
    local errfile = assert(fs.mktemp({ prefix = "stderr" }))
    local infile = nil
    local stdin = opts.stdin
    if type(stdin) == "string" then
        infile = assert(fs.mktemp({ prefix = "stdin" }))
        assert(fs.write(infile, stdin))
        stdin = { file = infile }
    end
    local out, code = dev_os.capture(
        argv,
        { cwd = root, env = env, unset = unset, stdin = stdin, stderr = errfile }
    )
    local err = fs.read(errfile) or ""
    fs.remove(errfile)
    if infile then
        fs.remove(infile)
    end
    return out, code, err
end

return M
