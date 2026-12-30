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

type Category = "dev" | "project"
type CategorySet = {
    ---the steps on the .dev Luau
    DEV: Category,
    ---the steps of the project type
    PROJECT: Category,
}
local Category: CategorySet = { DEV = "dev", PROJECT = "project" }

type Probe = {
    ---the command whose failure skips the step
    argv: { string },
    ---the warning a failed probe prints
    warning: string,
}

type Step = {
    ---the word that names this step alone
    word: string,
    ---the word that names every step of one kind, a `Category`
    category: Category,
    ---the command and its arguments, nil for a step that runs a function
    argv: { string }?,
    ---the folder to run in
    cwd: string?,
    ---the tools the step starts, empty for a step that starts none
    needs: { lintset.Need },
    ---true for a step too costly to run where the caller is, light when not true
    heavy: boolean?,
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

---What `--only`, `--skip`, `--list` and `--explain` ask for.
type Pick = {
    ---the words that pick steps, none for every step
    only: { string },
    ---the words that leave steps out
    skip: { string },
    ---true to print the picked steps and run none
    list: boolean,
    ---true to print what each picked step is and runs, and run none
    explain: boolean,
}

---The state of one run of the picked steps.
type Run = {
    ---the command's context
    ctx: command.Ctx,
    ---true to write no file
    check: boolean,
    ---the exit code of the step that ran last
    code: number,
}

local NO_PICK: Pick = { only = {}, skip = {}, list = false, explain = false }

local COMMANDS: { [string]: boolean } = {}

local M = { Command = Command, COMMANDS = COMMANDS }

---The `--only` flag that fmt and lint declare.
local pick_only: command.Flag = {
    name = "only",
    kind = "string",
    repeatable = true,
    help = "Run only the steps of this word or category, dev or project",
}
M.pick_only = pick_only

---The `--skip` flag that fmt and lint declare.
local pick_skip: command.Flag = {
    name = "skip",
    kind = "string",
    repeatable = true,
    help = "Leave out the steps of this word or category, even one that --only names",
}
M.pick_skip = pick_skip

---The `--list` flag that lint declares.
local pick_list: command.Flag = {
    name = "list",
    kind = "boolean",
    help = "Print the picked steps with their categories and run none",
}
M.pick_list = pick_list

---The `--explain` flag that lint declares.
local pick_explain: command.Flag = {
    name = "explain",
    kind = "boolean",
    help = "Print what each picked step is, needs and runs, and run none",
}
M.pick_explain = pick_explain

---The `--check` flag that fmt declares.
local check_flag: command.Flag = {
    name = "check",
    kind = "boolean",
    help = "Write no file, show each change as a diff and exit 1 when a file would change",
}
M.check_flag = check_flag

local CONFIG_NAMES = { "stylua.toml", ".stylua.toml" }

local CARGO = { binary = "cargo", hint = "Install rustup and put it on PATH." }
local MAKE = { binary = "make", hint = "Install make and put it on PATH." }
local STYLUA = { binary = "stylua", hint = "Install stylua and put it on PATH." }
local LUAU_ANALYZE = { binary = "luau-analyze", hint = "Install luau and put it on PATH." }
local AST_GREP = { binary = "ast-grep", hint = "Install ast-grep and put it on PATH." }
local NPM = { binary = "npm", hint = "Install node and put npm on PATH." }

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

local function project_step(word: string, argv: { string }, needs: { lintset.Need }): Step
    return { word = word, category = Category.PROJECT, argv = argv, needs = needs }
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
    return { project_step("make", argv, { MAKE }) }, nil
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

local function stylua_step(word: string, category: Category, files: { string }): Step
    return {
        word = word,
        category = category,
        needs = {},
        label = stylua_label(files),
        stylua = files,
    }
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
        return { stylua_step("dev-stylua", Category.DEV, files) }
    end
    local steps: { Step } = {
        {
            word = "dev-stylua",
            category = Category.DEV,
            argv = concat({ "stylua", "--check" }, files),
            cwd = root,
            needs = { STYLUA },
        },
    }
    if #luau > 0 then
        steps[#steps + 1] = {
            word = "dev-luau-analyze",
            category = Category.DEV,
            argv = concat({ "luau-analyze" }, luau),
            cwd = root,
            needs = { LUAU_ANALYZE },
        }
    end
    if #lua > 0 then
        steps[#steps + 1] = {
            word = "dev-selene",
            category = Category.DEV,
            needs = {},
            label = "selene lints on the Lua under .dev",
            run = function(ctx: command.Ctx): number
                local lint = lintset.new(ctx)
                lint:selene(lua)
                return lint:finish()
            end,
        }
    end
    steps[#steps + 1] = {
        word = "dev-comments",
        category = Category.DEV,
        needs = {},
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
    return { stylua_step("stylua", Category.PROJECT, files) }, nil
end

local function cargo_step(word: string, argv: { string }): Step
    return project_step(word, argv, { CARGO })
end

local function rust_steps(
    root: string,
    command_name: string,
    args: { string }
): ({ Step }?, string?)
    local steps: { Step } = {}
    if command_name == Command.LINT then
        local rustfmt = cargo_step("rustfmt", { "cargo", "+nightly", "fmt", "--check" })
        rustfmt.probe = {
            argv = { "cargo", "+nightly", "fmt", "--version" },
            warning = "Tool nightly rustfmt not found. Install it with rustup toolchain install nightly --component rustfmt.",
        }
        local clippy = cargo_step("clippy", {
            "cargo",
            "clippy",
            "--all-targets",
            "--all-features",
            "--",
            "-D",
            "warnings",
        })
        clippy.heavy = true
        steps = { rustfmt, clippy }
        if fs.is_file(root .. "/sgconfig.yml") then
            local scan = project_step(
                "ast-grep",
                { "ast-grep", "scan", "--globs", "!target/**" },
                { AST_GREP }
            )
            scan.cwd = root
            steps[#steps + 1] = scan
        end
    elseif command_name == Command.FMT then
        steps = { cargo_step("rustfmt", concat({ "cargo", "+nightly", "fmt" }, args)) }
    elseif command_name == Command.TEST then
        local nextest =
            cargo_step("nextest", concat({ "cargo", "nextest", "run", "--all-features" }, args))
        nextest.probe = {
            argv = { "cargo", "nextest", "--version" },
            warning = "Tool cargo-nextest not found. Install it with cargo install cargo-nextest --locked.",
        }
        steps = {
            nextest,
            cargo_step("doctest", concat({ "cargo", "test", "--doc", "--all-features" }, args)),
        }
    elseif command_name == Command.BUILD then
        steps = { cargo_step("build", concat({ "cargo", "build", "--release" }, args)) }
    elseif command_name == Command.RUN then
        steps = { cargo_step("run", concat({ "cargo", "run", "--" }, args)) }
    elseif command_name == Command.FETCH then
        local offline = { "env", "CARGO_NET_OFFLINE=false", "cargo" }
        local fetch = cargo_step("fetch", concat(offline, { "fetch", "--locked" }))
        fetch.cwd = root
        steps = { fetch }
        if fs.is_file(root .. "/deny.toml") then
            local deny = cargo_step("deny", concat(offline, { "deny", "fetch" }))
            deny.cwd = root
            deny.probe = {
                argv = { "cargo", "deny", "--version" },
                warning = "Tool cargo-deny not found. Install it with cargo install cargo-deny --locked.",
            }
            steps[#steps + 1] = deny
        end
    end
    return steps, nil
end

local function love2d_steps(
    root: string,
    command_name: string,
    args: { string }
): ({ Step }?, string?)
    if command_name == Command.RUN then
        local argv = concat({ "love", root }, args)
        local love = { binary = "love", hint = "Install love and put it on PATH." }
        return { project_step("love", argv, { love }) }, nil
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
        local godot = { binary = "godot", hint = "Install godot and put it on PATH." }
        return { project_step("godot", argv, { godot }) }, nil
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
    return { project_step("npm", concat(argv, args), { NPM }) }, nil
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

---Lay out the one table of steps a command runs, the .dev steps and then the project's.
---@param root the project root
---@param kind the project type, nil for an undetected one
---@param command_name the command
---@param args the words that reach the project's steps
---@return all every step in the order they run
---@return project the project's steps, nil when the type has no built-in for the command
---@return reason the sentence that says why the project has no step
local function step_table(
    root: string,
    kind: string?,
    command_name: string,
    args: { string }
): ({ Step }, { Step }?, string)
    local project_steps: { Step }? = nil
    local reason = no_built_in(command_name, Kind.NONE)
    if kind then
        project_steps, reason = plan(root, kind, command_name, args)
    end
    return concat(dev_steps(root, command_name), project_steps or {}), project_steps, reason
end

local function step_line(step: Step): string
    local words: { string } = {}
    for i, word in ipairs(step.argv or {}) do
        words[i] = shell_word(word)
    end
    return step.label or table.concat(words, " ")
end

---List the command lines a built-in runs, as `dev help <command>` prints them.
---@param root the project root
---@param kind the project type, `project.Kind.NONE` for an undetected one
---@param command_name the command
---@return lines one command per line, or a single sentence that says why there is none
function M.commands(root: string, kind: string, command_name: string): { string }
    local all, _, none_line = step_table(root, kind, command_name, {})
    if #all == 0 then
        return { none_line }
    end
    local lines: { string } = {}
    for _, step in ipairs(all) do
        lines[#lines + 1] = step_line(step)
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
    for _, need in ipairs(step.needs) do
        command.need(need.binary, need.hint)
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
    picked: { lintset.Check<Run> },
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
    local state: Run = { ctx = ctx, check = check, code = 0 }
    for index, pick in ipairs(picked) do
        pick.run(state)
        if state.code ~= 0 then
            first = if first == 0 then state.code else first
            if not steps[index].stylua then
                return first
            end
        end
    end
    return first
end

local function checks_of(steps: { Step }): { lintset.Check<Run> }
    local checks: { lintset.Check<Run> } = {}
    for _, step in ipairs(steps) do
        checks[#checks + 1] = {
            word = step.word,
            category = step.category,
            needs = step.needs,
            heavy = step.heavy,
            run = function(state: Run)
                state.code = run_step(state.ctx, step, state.check)
            end,
        }
    end
    return lintset.join_checks({}, checks)
end

local function split_gaps(words: { string }, gaps: { [string]: string }): ({ string }, { string })
    local kept: { string }, empty: { string } = {}, {}
    for _, word in ipairs(words) do
        local list = if gaps[word] then empty else kept
        list[#list + 1] = word
    end
    return kept, empty
end

local function known_words(checks: { lintset.Check<Run> }): { string }
    local words = lintset.check_words(checks)
    for _, name in ipairs({ Category.DEV, Category.PROJECT }) do
        if not table.find(words, name) then
            words[#words + 1] = name
        end
    end
    return words
end

local function describe(
    steps: { Step },
    picked: { lintset.Check<Run> },
    detail: boolean
): { string }
    local width = 0
    for _, step in ipairs(steps) do
        width = math.max(width, #step.word)
    end
    local lines: { string } = {}
    for index, step in ipairs(steps) do
        local line = `{step.word}{string.rep(" ", width - #step.word)}  {step.category}`
        if detail then
            local tools: { string } = {}
            for _, need in ipairs(step.needs) do
                tools[#tools + 1] = need.binary
            end
            local weight = if lintset.is_heavy(picked[index]) then "heavy" else "light"
            local needs = if #tools > 0 then table.concat(tools, ", ") else "no tool"
            line ..= `, {weight}, needs {needs}, runs {step_line(step)}`
        end
        lines[#lines + 1] = line
    end
    return lines
end

---Run the standard sequence of a command for the detected project type.
---
---1. A failed step stops the run with its code, but a built-in StyLua step lets the rest run.
---2. A command the type has no built-in for prints the usual message and returns 1.
---3. A fmt with no .lua file to format prints why and returns 0.
---4. A fmt or lint also covers the Luau and Lua under .dev, before the project's own steps.
---5. Each step has a word and a category, `dev` or `project`, which `only` and `skip` name.
---6. A category with no step here prints one line and exits 0, and an unknown word exits 2.
---@param ctx the command's context
---@param command_name the command
---@param args the words that reach the last step verbatim, and exit 2 when no step is a command
---@param pick what `--only`, `--skip`, `--list` and `--explain` ask for, every step when nil
---@param check true to write no file and pass `--check` to the last command step
---@return code 0 when every command passed
function M.run(
    ctx: command.Ctx,
    command_name: string,
    args: { string },
    pick: Pick?,
    check: boolean?
): number
    -- Lay out the table of steps, the .dev steps and then the project's
    local checking = check == true
    local choice = pick or NO_PICK
    local tail = if checking then concat({ "--check" }, args) else args
    local kind = project.detect_type(ctx.root)
    local all, project_steps, reason = step_table(ctx.root, kind, command_name, tail)
    local checks = checks_of(all)
    local project_count = #(project_steps or {})

    -- Set aside a category that holds no step here, which no word refuses
    local gaps: { [string]: string } = {}
    if #all == project_count then
        gaps[Category.DEV] = "No .luau or .lua file lies under .dev."
    end
    if project_count == 0 then
        gaps[Category.PROJECT] = reason
    end
    local only, only_gaps = split_gaps(choice.only, gaps)
    local skip = split_gaps(choice.skip, gaps)

    -- Refuse a word that names no step and no category
    local words = known_words(checks)
    for _, given in ipairs({ only, skip }) do
        for _, word in ipairs(given) do
            if not table.find(words, word) then
                return command.usage_error(
                    ctx,
                    `The word {word} names no check and no category. The words are {table.concat(
                        words,
                        ", "
                    )}.`
                )
            end
        end
    end

    -- Say each empty category, and finish when every word of `only` named one
    for _, category in ipairs(only_gaps) do
        command.note(`The category {category} holds no check here. {gaps[category]}`)
    end
    if #only == 0 and #only_gaps > 0 then
        return 0
    end

    -- Say why a table with no step at all has none
    if #all == 0 then
        if not project_steps then
            return unsupported(command_name, kind or Kind.NONE)
        end
        command.note(reason)
        return 0
    end

    -- Pick the steps the words select, in the order they run
    local picked, why = lintset.select_checks(checks, only, skip)
    if not picked then
        return command.usage_error(ctx, why or "The selection is empty.")
    end
    local by_word: { [string]: Step } = {}
    for _, step in ipairs(all) do
        by_word[step.word] = step
    end
    local chosen: { Step } = {}
    local with_project = false
    for _, pick_check in ipairs(picked) do
        local step = by_word[pick_check.word]
        chosen[#chosen + 1] = step
        with_project = with_project or step.category == Category.PROJECT
    end

    -- Say why the project has no step when the words leave it in
    if kind and #choice.only == 0 and project_count == 0 then
        command.note(reason)
    end

    -- Print the picked steps in place of a run
    if choice.list or choice.explain then
        for _, line in ipairs(describe(chosen, picked, choice.explain)) do
            command.say(line)
        end
        return 0
    end

    -- Give the words to the .dev steps when no project step is picked, then run
    if not with_project then
        with_args(chosen, tail)
    end
    return run_steps(ctx, picked, chosen, args, checking)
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
        local pick: Pick = {
            only = shape.words(opts.only),
            skip = shape.words(opts.skip),
            list = opts.list == true,
            explain = opts.explain == true,
        }
        return M.run(ctx, command_name, words, pick, opts.check == true)
    end
end

return M
