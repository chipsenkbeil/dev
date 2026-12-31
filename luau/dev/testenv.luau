--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")
local project = require("@dev/project")
local runtime = require("@dev/runtime")

local M = {}

export type Fake = {
    ---exit status
    code: (number | { number })?,
    ---text written to standard output
    out: (string | { string })?,
    ---text written to standard error
    err: (string | { string })?,
}

export type CommandOpts = {
    ---more environment variables
    env: { [string]: string }?,
    ---text for dev's standard input, or `{ file = path }` for a file to read
    stdin: (string | { file: string })?,
    ---variable names to remove from the environment
    unset: { string }?,
    ---start from an empty environment plus PATH, in place of dev's own
    clean_env: boolean?,
    ---words placed before dev's binary, to run dev under a wrapper
    wrap: { string }?,
}

local made: { string } = {}
local suite_made: { string } = {}
local in_case = false

---Make a temporary directory for one test, which the test runner removes when the case ends.
---
---With `suite`, or when no case is running (as at module load), the directory lives until the
---suite ends, to let a module-level cache hold it across cases.
---@param opts `suite` keeps the directory until the suite ends
---@return the new directory
function M.tempdir(opts: { suite: boolean? }?): string
    local dir = assert(fs.mktemp({ prefix = "test", dir = true }))
    if in_case and not (opts and opts.suite) then
        made[#made + 1] = dir
    else
        suite_made[#suite_made + 1] = dir
    end
    return dir
end

---Start a case, so that `tempdir` hands its directories to the case.
function M.begin_case()
    made = {}
    in_case = true
end

---End the case and hand over the directories it made, forgetting them.
---@return the directories, oldest first
function M.drain(): { string }
    local dirs = made
    made = {}
    in_case = false
    return dirs
end

---Hand over the suite directories made so far and forget them.
---@return the directories, oldest first
function M.drain_suite(): { string }
    local dirs = suite_made
    suite_made = {}
    return dirs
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

local function answer(
    value: string | number | { string } | { number },
    render: (text: string) -> string
): { string }
    if type(value) ~= "table" then
        return { render(tostring(value)) }
    end
    assert(#value > 0, "A fake answer list needs at least one entry.")
    local lines: { string } = { 'case "$n" in' }
    for i = 1, #value do
        local label = if i < #value then tostring(i) else "*"
        lines[#lines + 1] = `{label}) {render(tostring(value[i]))};;`
    end
    lines[#lines + 1] = "esac"
    return lines
end

---Put an executable named `name` in `root/bin`.
---
---The command prints `out` and `err`, appends its arguments as one NUL-ended record to
---`root/bin/<name>.log` and exits with `code`. Each of the three also takes a list: the
---Nth call uses the Nth entry and the last entry repeats.
---@param root project directory
---@param name command name
---@param spec what the command prints and returns, `code` 0 and empty text when nil
function M.fake(root: string, name: string, spec: Fake?)
    local code: number | { number } = 0
    local out: string | { string } = ""
    local err: string | { string } = ""
    if spec then
        code = if spec.code ~= nil then spec.code else code
        out = if spec.out ~= nil then spec.out else out
        err = if spec.err ~= nil then spec.err else err
    end
    local bin = root .. "/bin"
    assert(fs.mkdir(bin, { parents = true }))
    local path = bin .. "/" .. name
    local log = os.quote(path .. ".log")
    local lines: { string } = {
        "#!/bin/sh",
        "printf '%s\\0' \"$*\" >> " .. log,
        `n=$(( $(tr -cd '\\000' < {log} | wc -c) ))`,
    }
    local parts: { { string } } = {
        answer(out, function(text: string)
            return "printf '%s' " .. os.quote(text)
        end),
        answer(err, function(text: string)
            return `printf '%s' {os.quote(text)} >&2`
        end),
        answer(code, function(status: string)
            return `exit {status}`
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
    assert(os.run({ "chmod", "755", path }) == 0, "chmod failed")
end

---List the arguments a fake command logged.
---@param root project directory
---@param name command name
---@return one entry per call, in call order, with a newline in an argument kept
function M.calls(root: string, name: string): { string }
    local path = root .. "/bin/" .. name .. ".log"
    local text = fs.read(path) or ""
    local records = string.split(text, "\0")
    local last = table.remove(records)
    assert(
        last == "",
        `The log {path} holds text with no NUL end. Write each call with printf '%s\\0' "$*".`
    )
    return records
end

---Run dev in `root` with `root/bin` first on PATH.
---@param root project directory
---@param words command line after `dev`
---
---With `clean_env`, dev sees only PATH and `env`, and every other variable in dev's own
---environment and in `os.defaults.env` is removed. `unset` removes more names.
---
---With `wrap`, its words come first in the argv, ahead of dev's binary, so dev runs under a
---wrapper such as `sandbox-exec -p PROFILE`. The list stays as given, and an empty list runs
---dev alone.
---@param opts `env`, `stdin`, `unset`, `clean_env` and `wrap`, all optional
---@return standard output
---@return code the wrapper's exit code, which is dev's when the wrapper execs dev
---@return standard error alone
function M.command(root: string, words: { string }, opts: CommandOpts?): (string, number, string)
    local given: CommandOpts = opts or {}
    local argv: { string } = {}
    for _, word in ipairs(given.wrap or {}) do
        argv[#argv + 1] = word
    end
    argv[#argv + 1] = runtime.exe
    for _, word in ipairs(words) do
        argv[#argv + 1] = word
    end
    local env: { [string]: string | number } = { PATH = `{root}/bin:{os.getenv("PATH") or ""}` }
    for name, value in pairs(given.env or {}) do
        env[name] = value
    end
    local unset: { string } = {}
    for _, name in ipairs(given.unset or {}) do
        unset[#unset + 1] = name
    end
    if given.clean_env then
        local names: { [string]: boolean } = {}
        for name in pairs(os.vars()) do
            names[name] = true
        end
        for name in pairs(os.defaults.env) do
            names[name] = true
        end
        for name in pairs(names) do
            if env[name] == nil then
                unset[#unset + 1] = name
            end
        end
    end
    local errfile = assert(fs.mktemp({ prefix = "stderr" }))
    local infile: string? = nil
    local stdin: { file: string }? = nil
    local given_stdin = given.stdin
    if type(given_stdin) == "string" then
        local made = assert(fs.mktemp({ prefix = "stdin" }))
        assert(fs.write(made, given_stdin))
        infile = made
        stdin = { file = made }
    elseif given_stdin then
        stdin = given_stdin
    end
    local out, code =
        os.capture(argv, { cwd = root, env = env, unset = unset, stdin = stdin, stderr = errfile })
    local err = fs.read(errfile) or ""
    fs.remove(errfile)
    if infile then
        fs.remove(infile)
    end
    return out, code, err
end

return M
