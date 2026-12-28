--!strict
local os = require("@dev/os")
local fs = require("@dev/fs")
local glob = require("@dev/glob")
local json = require("@dev/json")
local project = require("@dev/project")
local lintset = require("@dev/lintset")
local diff = require("@dev/diff")
local stylua = require("@dev/stylua")
local command = require("@dev/command")
local shape = require("@dev/shape")

local Kind = project.Kind

type Command = "lint" | "fmt" | "test" | "build" | "run" | "fetch"
type CommandSet = {
    ---the lint command
    LINT: Command,
    ---the fmt command
    FMT: Command,
    ---the test command
    TEST: Command,
    ---the build command
    BUILD: Command,
    ---the run command
    RUN: Command,
    ---the fetch command
    FETCH: Command,
}
local Command: CommandSet = {
    LINT = "lint",
    FMT = "fmt",
    TEST = "test",
    BUILD = "build",
    RUN = "run",
    FETCH = "fetch",
}

type Only = "dev" | "project"
type OnlySet = {
    ---the .dev Luau
    DEV: Only,
    ---the project type
    PROJECT: Only,
}
local Only: OnlySet = { DEV = "dev", PROJECT = "project" }

type Probe = {
    ---the command whose failure skips the step
    argv: { string },
    ---the warning a failed probe prints
    warning: string,
}

type Step = {
    ---the command and its arguments, nil for a step that runs a function
    argv: { string }?,
    ---the folder to run in
    cwd: string?,
    ---the binaries the step needs, each as the binary and the sentence that says how to get it
    needs: { { string } }?,
    ---a check that must pass before the step runs
    probe: Probe?,
    ---what `dev help` shows for a step that runs a function
    label: string?,
    ---runs the step in place of a command
    run: ((ctx: command.Ctx) -> number)?,
    ---the files the built-in StyLua formats, or checks under `--check`, in place of a command
    stylua: { string }?,
}

type Planner = (root: string, command_name: string, args: { string }) -> ({ Step }?, string?)

local COMMANDS: { [string]: boolean } = {}

local M = { Command = Command, COMMANDS = COMMANDS }

---The `--only` flag that fmt and lint declare.
local only_flag: command.Flag = {
    name = "only",
    kind = "string",
    choices = { Only.DEV, Only.PROJECT },
    help = "Run one scope, the .dev Luau or the project type",
}
M.only_flag = only_flag

---The `--check` flag that fmt declares.
local check_flag: command.Flag = {
    name = "check",
    kind = "boolean",
    help = "Write no file, show each change as a diff and exit 1 when a file would change",
}
M.check_flag = check_flag

local CONFIG_NAMES = { "stylua.toml", ".stylua.toml" }

local CARGO = { "cargo", "Install rustup and put it on PATH." }
local MAKE = { "make", "Install it with xcode-select --install." }

local function concat<T>(base: { T }, extra: { T }): { T }
    local out: { T } = {}
    for _, word in ipairs(base) do
        out[#out + 1] = word
    end
    for _, word in ipairs(extra) do
        out[#out + 1] = word
    end
    return out
end

local function shell_word(word: string): string
    if word:find("^[%w_@%%+=:,./-]+$") then
        return word
    end
    return os.quote(word)
end

local function has_make_target(root: string, target: string): boolean
    local text = fs.read(root .. "/Makefile")
    if not text then
        return false
    end
    for line in text:gmatch("[^\n]+") do
        if line:find("^" .. target .. "%s*:") then
            return true
        end
    end
    return false
end

local function node_script(root: string, name: string): boolean
    local text = fs.read(root .. "/package.json")
    local doc: unknown = text and json.decode(text)
    local scripts = shape.field(doc, "scripts")
    if type(scripts) ~= "table" then
        return false
    end
    local value = shape.field(scripts, name)
    return value ~= nil and value ~= false and value ~= json.null
end

local function make_steps(
    root: string,
    command_name: string,
    args: { string }
): ({ Step }?, string?)
    if not has_make_target(root, command_name) then
        return nil, "The Makefile has no " .. command_name .. " target."
    end
    local argv = concat({ "make", "-C", root, command_name }, args)
    return { { argv = argv, needs = { MAKE } } }, nil
end

local function nul_split(text: string): { string }
    local items: { string } = {}
    for item in text:gmatch("([^%z]+)") do
        items[#items + 1] = item
    end
    return items
end

local function git_lua_files(root: string): { string }?
    local out, code = os.capture({
        "git",
        "-C",
        root,
        "ls-files",
        "-z",
        "--cached",
        "--others",
        "--exclude-standard",
        "--",
        "*.lua",
    }, { stderr = "null" })
    if code ~= 0 then
        return nil
    end
    local files: { string } = {}
    for _, path in ipairs(nul_split(out)) do
        if fs.is_file(root .. "/" .. path) and not fs.is_link(root .. "/" .. path) then
            files[#files + 1] = root .. "/" .. path
        end
    end
    return files
end

local function find_lua_files(root: string): { string }
    local found = glob.walk(root, {
        hidden = true,
        gitignore = false,
        include = { "*.lua" },
        exclude = { ".git", ".jj" },
    }) or {}
    local files: { string } = {}
    for _, path in ipairs(found) do
        files[#files + 1] = root .. "/" .. path
    end
    return files
end

local function lua_files(root: string): { string }
    local files = git_lua_files(root) or find_lua_files(root)
    local dev_prefix = root .. "/.dev/"
    local kept: { string } = {}
    for _, file in ipairs(files) do
        if file:sub(1, #dev_prefix) ~= dev_prefix then
            kept[#kept + 1] = file
        end
    end
    table.sort(kept)
    return kept
end

local function dev_luau_files(root: string): { string }
    if not fs.is_dir(root .. "/.dev") then
        return {}
    end
    local found = glob.walk(root .. "/.dev", {
        hidden = true,
        gitignore = false,
        include = { "*.luau", "*.lua" },
    }) or {}
    local files: { string } = {}
    for _, path in ipairs(found) do
        files[#files + 1] = ".dev/" .. path
    end
    return files
end

local function dev_comment_checks(ctx: command.Ctx, files: { string }): number
    local lint = lintset.new(ctx)
    lint:step("Linting .dev comments")
    for _, file in ipairs(files) do
        lint:comment_spacing(file, "--")
        lint:comment_runs(file, "--")
        lint:comment_width(file)
    end
    return lint:finish()
end

local function parent_dir(path: string): string?
    return path:match("^(.*)/[^/]+$")
end

local function absolute(root: string, file: string): string
    if file:sub(1, 1) == "/" then
        return file
    end
    return `{root}/{file}`
end

local function stylua_label(files: { string }): string
    local words = { "stylua (built in)" }
    for _, file in ipairs(files) do
        words[#words + 1] = shell_word(file)
    end
    return table.concat(words, " ")
end

local function stylua_step(files: { string }): Step
    return { label = stylua_label(files), stylua = files }
end

local function find_config(root: string, file: string, known: { [string]: string }): string
    local seen: { string } = {}
    local found = ""
    local dir = parent_dir(file)
    while dir do
        local cached = known[dir]
        if cached then
            found = cached
            break
        end
        seen[#seen + 1] = dir
        for _, name in ipairs(CONFIG_NAMES) do
            if fs.is_file(`{dir}/{name}`) then
                found = `{dir}/{name}`
                break
            end
        end
        if found ~= "" or dir == root then
            break
        end
        dir = parent_dir(dir)
    end
    for _, folder in ipairs(seen) do
        known[folder] = found
    end
    return found
end

local function load_configs(
    root: string,
    files: { string }
): ({ [string]: string }?, { [string]: string })
    local known: { [string]: string } = {}
    local config_of: { [string]: string } = {}
    local texts: { [string]: string } = {}
    for _, file in ipairs(files) do
        local path = find_config(root, absolute(root, file), known)
        config_of[file] = path
        if path ~= "" and texts[path] == nil then
            local text = fs.read(path)
            if text == nil then
                command.note(`{path}: cannot read the config`)
                return nil, config_of
            end
            local made, why = stylua.format("", text)
            if made == nil then
                command.note(`{path}: {why or "StyLua refuses the config"}`)
                return nil, config_of
            end
            texts[path] = text
        end
    end
    return texts, config_of
end

local function run_stylua(ctx: command.Ctx, files: { string }, check: boolean): number
    local texts, config_of = load_configs(ctx.root, files)
    if not texts then
        return 1
    end
    local failed = false
    for _, file in ipairs(files) do
        local path = absolute(ctx.root, file)
        local source = fs.read(path)
        if source == nil then
            command.note(`{file}: cannot read the file`)
            failed = true
            continue
        end
        local config = config_of[file]
        local formatted, why = stylua.format(source, config ~= "" and texts[config] or nil)
        if formatted == nil then
            command.note(`{file}: {why or "StyLua cannot format the file"}`)
            failed = true
        elseif formatted ~= source then
            if check then
                command.relay(
                    diff.unified(source, formatted, { old_label = file, new_label = file })
                )
                failed = true
            else
                local written, write_why = fs.write(path, formatted)
                if not written then
                    command.note(`{file}: {write_why or "cannot write the file"}`)
                    failed = true
                end
            end
        end
    end
    return if failed then 1 else 0
end

local function dev_steps(root: string, command_name: string): { Step }
    if command_name ~= Command.FMT and command_name ~= Command.LINT then
        return {}
    end
    local files = dev_luau_files(root)
    if #files == 0 then
        return {}
    end
    local luau: { string }, lua: { string } = {}, {}
    for _, file in ipairs(files) do
        local list = file:find("%.luau$") and luau or lua
        list[#list + 1] = file
    end
    if command_name == Command.FMT then
        return { stylua_step(files) }
    end
    local stylua_need = { "stylua", "Install stylua and put it on PATH." }
    local steps: { Step } = {
        { argv = concat({ "stylua", "--check" }, files), cwd = root, needs = { stylua_need } },
    }
    if #luau > 0 then
        steps[#steps + 1] = {
            argv = concat({ "luau-analyze" }, luau),
            cwd = root,
            needs = { { "luau-analyze", "Install luau and put it on PATH." } },
        }
    end
    if #lua > 0 then
        steps[#steps + 1] = {
            label = "selene lints on the Lua under .dev",
            run = function(ctx: command.Ctx): number
                local lint = lintset.new(ctx)
                lint:selene(lua)
                return lint:finish()
            end,
        }
    end
    steps[#steps + 1] = {
        label = "comment checks on the Luau under .dev",
        run = function(ctx: command.Ctx): number
            return dev_comment_checks(ctx, files)
        end,
    }
    return steps
end

local function stylua_steps(root: string): ({ Step }?, string?)
    local files = lua_files(root)
    if #files == 0 then
        return {}, "No .lua file lies under the project root. Nothing to format."
    end
    return { stylua_step(files) }, nil
end

local function steps_of(...: Step): { Step }
    return { ... }
end

local function rust_steps(
    root: string,
    command_name: string,
    args: { string }
): ({ Step }?, string?)
    local steps: { Step } = {}
    if command_name == Command.LINT then
        steps = steps_of({
            argv = { "cargo", "+nightly", "fmt", "--check" },
            probe = {
                argv = { "cargo", "+nightly", "fmt", "--version" },
                warning = "Tool nightly rustfmt not found. Install it with rustup toolchain install nightly --component rustfmt.",
            },
        }, {
            argv = {
                "cargo",
                "clippy",
                "--all-targets",
                "--all-features",
                "--",
                "-D",
                "warnings",
            },
        })
        if fs.is_file(root .. "/sgconfig.yml") then
            steps[#steps + 1] = {
                argv = { "ast-grep", "scan", "--globs", "!target/**" },
                cwd = root,
                needs = { { "ast-grep", "Install ast-grep and put it on PATH." } },
            }
        end
    elseif command_name == Command.FMT then
        steps = steps_of({ argv = concat({ "cargo", "+nightly", "fmt" }, args) })
    elseif command_name == Command.TEST then
        steps = steps_of({
            argv = concat({ "cargo", "nextest", "run", "--all-features" }, args),
            probe = {
                argv = { "cargo", "nextest", "--version" },
                warning = "Tool cargo-nextest not found. Install it with cargo install cargo-nextest --locked.",
            },
        }, { argv = concat({ "cargo", "test", "--doc", "--all-features" }, args) })
    elseif command_name == Command.BUILD then
        steps = steps_of({ argv = concat({ "cargo", "build", "--release" }, args) })
    elseif command_name == Command.RUN then
        steps = steps_of({ argv = concat({ "cargo", "run", "--" }, args) })
    elseif command_name == Command.FETCH then
        local offline = { "env", "CARGO_NET_OFFLINE=false", "cargo" }
        steps = steps_of({ argv = concat(offline, { "fetch", "--locked" }), cwd = root })
        if fs.is_file(root .. "/deny.toml") then
            steps[#steps + 1] = {
                argv = concat(offline, { "deny", "fetch" }),
                cwd = root,
                probe = {
                    argv = { "cargo", "deny", "--version" },
                    warning = "Tool cargo-deny not found. Install it with cargo install cargo-deny --locked.",
                },
            }
        end
    end
    steps[1].needs = { CARGO }
    return steps, nil
end

local function love2d_steps(
    root: string,
    command_name: string,
    args: { string }
): ({ Step }?, string?)
    if command_name == Command.RUN then
        local argv = concat({ "love", root }, args)
        return { { argv = argv, needs = { { "love", "Install love and put it on PATH." } } } }, nil
    elseif command_name == Command.TEST or command_name == Command.LINT then
        return make_steps(root, command_name, args)
    elseif command_name == Command.FMT then
        return stylua_steps(root)
    end
    return nil, nil
end

local function lua_steps(root: string, command_name: string, args: { string }): ({ Step }?, string?)
    if command_name == Command.FMT then
        return stylua_steps(root)
    end
    return make_steps(root, command_name, args)
end

local function godot_steps(
    root: string,
    command_name: string,
    args: { string }
): ({ Step }?, string?)
    if command_name == Command.RUN then
        local argv = concat({ "godot", "--path", root }, args)
        return { { argv = argv, needs = { { "godot", "Install godot and put it on PATH." } } } },
            nil
    end
    return nil, nil
end

local function node_steps(
    root: string,
    command_name: string,
    args: { string }
): ({ Step }?, string?)
    if not node_script(root, command_name) then
        return nil, "The package.json has no " .. command_name .. " script."
    end
    local argv = { "npm", "--prefix", root, "run", command_name }
    if #args > 0 then
        argv[#argv + 1] = "--"
    end
    return {
        { argv = concat(argv, args), needs = { { "npm", "Install node and put npm on PATH." } } },
    },
        nil
end

local PLANS: { [string]: Planner } = {
    [Kind.RUST] = rust_steps,
    [Kind.LOVE2D] = love2d_steps,
    [Kind.LUA] = lua_steps,
    [Kind.GODOT] = godot_steps,
    [Kind.NODE] = node_steps,
    [Kind.MAKE] = make_steps,
}

local function no_built_in(command_name: string, kind: string): string
    local subject = kind == Kind.NONE and "an undetected project" or kind .. " projects"
    return "There is no built-in " .. command_name .. " for " .. subject .. "."
end

local function plan(
    root: string,
    kind: string,
    command_name: string,
    args: { string }
): ({ Step }?, string)
    local build = PLANS[kind]
    local steps: { Step }? = nil
    local none_line: string? = nil
    if build then
        steps, none_line = build(root, command_name, args)
    end
    return steps, none_line or no_built_in(command_name, kind)
end

---List the command lines a built-in runs, as `dev help <command>` prints them.
---@param root the project root
---@param kind the project type, `project.Kind.NONE` for an undetected one
---@param command_name the command
---@return lines one command per line, or a single sentence that says why there is none
function M.commands(root: string, kind: string, command_name: string): { string }
    local steps, none_line = plan(root, kind, command_name, {})
    local all = dev_steps(root, command_name)
    if steps then
        for _, step in ipairs(steps) do
            all[#all + 1] = step
        end
    end
    if #all == 0 then
        return { none_line }
    end
    local lines: { string } = {}
    for _, step in ipairs(all) do
        local words: { string } = {}
        for i, word in ipairs(step.argv or {}) do
            words[i] = shell_word(word)
        end
        lines[#lines + 1] = step.label or table.concat(words, " ")
    end
    return lines
end

local function unsupported(command_name: string, kind: string): number
    command.note(no_built_in(command_name, kind))
    return 1
end

local function probe_fails(probe: Probe): boolean
    local code = os.run(probe.argv, { stdout = "null", stderr = "null" })
    if code == 0 then
        return false
    end
    command.note(probe.warning)
    return true
end

local function with_args(steps: { Step }, args: { string }): { Step }
    for i = #steps, 1, -1 do
        local argv = steps[i].argv
        if argv then
            steps[i].argv = concat(argv, args)
            return steps
        end
    end
    return steps
end

local function run_step(ctx: command.Ctx, step: Step, check: boolean): number
    if step.run then
        return step.run(ctx)
    end
    if step.stylua then
        return run_stylua(ctx, step.stylua, check)
    end
    for _, need in ipairs(step.needs or {}) do
        command.need(need[1], need[2])
    end
    if step.probe and probe_fails(step.probe) then
        return 1
    end
    local argv = assert(step.argv, "a step has neither a command nor a function")
    command.show(ctx, argv)
    return os.run(argv, { cwd = step.cwd }) or 1
end

local function takes_words(steps: { Step }): boolean
    for _, step in ipairs(steps) do
        if step.argv then
            return true
        end
    end
    return false
end

local function run_steps(
    ctx: command.Ctx,
    steps: { Step },
    words: { string },
    check: boolean
): number
    -- Refuse a word that no step takes
    if #words > 0 and not takes_words(steps) then
        return command.usage_error(
            ctx,
            `Unknown argument {words[1]}. No step of this command takes words.`
        )
    end

    -- Refuse a config StyLua refuses before any step writes a file
    for _, step in ipairs(steps) do
        if step.stylua and not load_configs(ctx.root, step.stylua) then
            return 1
        end
    end

    -- Run every built-in StyLua step, so one that fails hides no file of the next
    local first = 0
    for _, step in ipairs(steps) do
        local code = run_step(ctx, step, check)
        if code ~= 0 then
            first = if first == 0 then code else first
            if not step.stylua then
                return first
            end
        end
    end
    return first
end

---Run the standard sequence of a command for the detected project type.
---
---1. A failed step stops the run with its code, but a built-in StyLua step lets the rest run.
---2. A command the type has no built-in for prints the usual message and returns 1.
---3. A fmt with no .lua file to format prints why and returns 0.
---4. A fmt or lint also covers the Luau and Lua under .dev, before the project's own steps.
---5. Scope `dev` runs only the .dev steps and scope `project` only the project's.
---@param ctx the command's context
---@param command_name the command
---@param args the words that reach the last step verbatim, and exit 2 when no step is a command
---@param scope `dev` or `project` to run one scope, nil for both
---@param check true to write no file and pass `--check` to the last command step
---@return code 0 when every command passed
function M.run(
    ctx: command.Ctx,
    command_name: string,
    args: { string },
    scope: string?,
    check: boolean?
): number
    local checking = check == true
    local tail = if checking then concat({ "--check" }, args) else args
    local dev_scope_steps: { Step } = if scope == Only.PROJECT
        then {}
        else dev_steps(ctx.root, command_name)
    if scope == Only.DEV then
        if #dev_scope_steps == 0 then
            command.note("No .luau or .lua file lies under .dev. Nothing to do.")
            return 0
        end
        return run_steps(ctx, with_args(dev_scope_steps, tail), args, checking)
    end
    local kind = project.detect_type(ctx.root)
    local steps: { Step }? = nil
    local reason: string? = nil
    if kind then
        steps, reason = plan(ctx.root, kind, command_name, tail)
    end
    if #dev_scope_steps == 0 then
        if not steps then
            return unsupported(command_name, kind or Kind.NONE)
        end
        if #steps == 0 then
            command.note(reason or "")
            return 0
        end
        return run_steps(ctx, steps, args, checking)
    end
    if steps and #steps > 0 then
        return run_steps(ctx, concat(dev_scope_steps, steps), args, checking)
    end
    if reason then
        command.note(reason)
    end
    return run_steps(ctx, with_args(dev_scope_steps, tail), args, checking)
end

-- every field of CommandSet holds a Command, so each value iterated is one
for _, name in pairs(Command :: { [string]: Command }) do
    M.COMMANDS[name] = true
end

---Make the run function of a project-type command's spec.
---
---Every word the command does not declare, flags included, and the words after `--` reach the
---last step in the order typed.
---@param command_name the command
---@return the function that runs the command
function M.runner(
    command_name: string
): (opts: command.Opts, args: command.Args, ctx: command.Ctx) -> number
    return function(opts: command.Opts, args: command.Args, ctx: command.Ctx): number
        local words = concat(shape.words(args.rest), ctx.passthrough or {})
        return M.run(ctx, command_name, words, shape.text(opts.only), opts.check == true)
    end
end

return M
