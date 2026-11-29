--!nonstrict
-- Strict typing is adopted folder by folder.
local dev_os = require("@dev/os")
local fs = require("@dev/fs")
local json = require("@dev/json")
local project = require("@dev/project")
local lintset = require("@dev/lintset")
local dev_command = require("@dev/command")

local Kind = project.Kind

---@enum dev.cmd.types.Command
local Command = {
    LINT = "lint",
    FMT = "fmt",
    TEST = "test",
    BUILD = "build",
    RUN = "run",
    FETCH = "fetch",
}

---@enum dev.cmd.types.Scope
local Scope = { DEV = "dev", PROJECT = "project" }

---@class dev.cmd.types.Need
---@field [1] string the binary the step runs
---@field [2] string how to install it

---@class dev.cmd.types.Step
---@field argv string[]? the command and its arguments, nil for an in-process step
---@field label string? what an in-process step does, as `dev help` shows it
---@field run (fun(ctx: dev.Ctx): integer)? the in-process step, which returns its exit code
---@field cwd string? the directory to run in, the current one when nil
---@field needs dev.cmd.types.Need[]? binaries that must be on PATH before the step runs
---@field probe { argv: string[], warning: string }? a command that must succeed, else the warning is printed

---@class dev.cmd.types
---@field Command table<string, dev.cmd.types.Command> the commands the project type decides
---@field Scope table<string, dev.cmd.types.Scope> the values of the `--only` flag of fmt and lint
---@field COMMANDS table<string, boolean> the same commands as a set of names
local M = { Command = Command, Scope = Scope, COMMANDS = {} }

---The `--only` flag that fmt and lint declare.
---@type dev.spec.Flag
M.only_flag = {
    name = "only",
    kind = "string",
    choices = { Scope.DEV, Scope.PROJECT },
    help = "Run one scope, the .dev Luau or the project type",
}

local CARGO = { "cargo", "brew install rustup" }
local MAKE = { "make", "xcode-select --install" }

local function concat(base, extra)
    local out = {}
    for _, word in ipairs(base) do
        out[#out + 1] = word
    end
    for _, word in ipairs(extra) do
        out[#out + 1] = word
    end
    return out
end

local function shell_word(word)
    if word:find("^[%w_@%%+=:,./-]+$") then
        return word
    end
    return dev_os.quote(word)
end

local function has_make_target(root, target)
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

local function node_script(root, name)
    local text = fs.read(root .. "/package.json")
    local doc = text and json.decode(text)
    local scripts = type(doc) == "table" and doc.scripts
    if type(scripts) ~= "table" then
        return false
    end
    local value = scripts[name]
    return value ~= nil and value ~= false and value ~= json.null
end

local function make_steps(root, command_name, args)
    if not has_make_target(root, command_name) then
        return nil, "The Makefile has no " .. command_name .. " target."
    end
    local argv = concat({ "make", "-C", root, command_name }, args)
    return { { argv = argv, needs = { MAKE } } }
end

local function nul_split(text)
    local items = {}
    for item in text:gmatch("([^%z]+)") do
        items[#items + 1] = item
    end
    return items
end

local function git_lua_files(root)
    local out, code = dev_os.capture({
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
    local files = {}
    for _, path in ipairs(nul_split(out)) do
        if fs.is_file(root .. "/" .. path) and not fs.is_link(root .. "/" .. path) then
            files[#files + 1] = root .. "/" .. path
        end
    end
    return files
end

local function find_lua_files(root)
    local out = dev_os.capture({
        "find",
        root,
        "(",
        "-name",
        ".git",
        "-o",
        "-name",
        ".jj",
        ")",
        "-prune",
        "-o",
        "-type",
        "f",
        "-name",
        "*.lua",
        "-print0",
    }, { stderr = "null" })
    return nul_split(out)
end

local function lua_files(root)
    local files = git_lua_files(root) or find_lua_files(root)
    local dev_prefix = root .. "/.dev/"
    local kept = {}
    for _, file in ipairs(files) do
        if file:sub(1, #dev_prefix) ~= dev_prefix then
            kept[#kept + 1] = file
        end
    end
    table.sort(kept)
    return kept
end

local function dev_luau_files(root)
    if not fs.is_dir(root .. "/.dev") then
        return {}
    end
    local out = dev_os.capture({
        "find",
        ".dev",
        "-type",
        "f",
        "(",
        "-name",
        "*.luau",
        "-o",
        "-name",
        "*.lua",
        ")",
        "-print0",
    }, { cwd = root, stderr = "null" })
    local files = nul_split(out)
    table.sort(files)
    return files
end

local function dev_comment_checks(ctx, files)
    local lint = lintset.new(ctx)
    lint:step("Linting .dev comments")
    for _, file in ipairs(files) do
        lint:comment_spacing(file, "--")
        lint:comment_runs(file, "--")
        lint:comment_width(file)
    end
    return lint:finish()
end

local function dev_steps(root, command_name)
    if command_name ~= Command.FMT and command_name ~= Command.LINT then
        return {}
    end
    local files = dev_luau_files(root)
    if #files == 0 then
        return {}
    end
    local luau, lua = {}, {}
    for _, file in ipairs(files) do
        local list = file:find("%.luau$") and luau or lua
        list[#list + 1] = file
    end
    local stylua = { "stylua", "brew install stylua" }
    if command_name == Command.FMT then
        return { { argv = concat({ "stylua" }, files), cwd = root, needs = { stylua } } }
    end
    local steps = {
        { argv = concat({ "stylua", "--check" }, files), cwd = root, needs = { stylua } },
    }
    if #luau > 0 then
        steps[#steps + 1] = {
            argv = concat({ "luau-analyze" }, luau),
            cwd = root,
            needs = { { "luau-analyze", "brew install luau" } },
        }
    end
    if #lua > 0 then
        steps[#steps + 1] = {
            argv = concat({ "selene" }, lua),
            cwd = root,
            needs = { { "selene", "brew install selene" } },
        }
    end
    steps[#steps + 1] = {
        label = "comment checks on the Luau under .dev",
        run = function(ctx)
            return dev_comment_checks(ctx, files)
        end,
    }
    return steps
end

local function stylua_steps(root, args)
    local files = lua_files(root)
    if #files == 0 then
        return {}, "No .lua file lies under the project root. Nothing to format."
    end
    local argv = concat({ "stylua" }, args)
    for _, file in ipairs(files) do
        argv[#argv + 1] = file
    end
    return { { argv = argv, needs = { { "stylua", "brew install stylua" } } } }
end

local function rust_steps(root, command_name, args)
    local steps
    if command_name == Command.LINT then
        steps = {
            {
                argv = { "cargo", "+nightly", "fmt", "--check" },
                probe = {
                    argv = { "cargo", "+nightly", "fmt", "--version" },
                    warning = "Tool nightly rustfmt not found. Install it with rustup toolchain install nightly --component rustfmt.",
                },
            },
            {
                argv = {
                    "cargo",
                    "clippy",
                    "--all-targets",
                    "--all-features",
                    "--",
                    "-D",
                    "warnings",
                },
            },
        }
        if fs.is_file(root .. "/sgconfig.yml") then
            steps[#steps + 1] = {
                argv = { "ast-grep", "scan", "--globs", "!target/**" },
                cwd = root,
                needs = { { "ast-grep", "brew install ast-grep" } },
            }
        end
    elseif command_name == Command.FMT then
        steps = { { argv = concat({ "cargo", "+nightly", "fmt" }, args) } }
    elseif command_name == Command.TEST then
        steps = {
            {
                argv = concat({ "cargo", "nextest", "run", "--all-features" }, args),
                probe = {
                    argv = { "cargo", "nextest", "--version" },
                    warning = "Tool cargo-nextest not found. Install it with cargo install cargo-nextest --locked.",
                },
            },
            { argv = concat({ "cargo", "test", "--doc", "--all-features" }, args) },
        }
    elseif command_name == Command.BUILD then
        steps = { { argv = concat({ "cargo", "build", "--release" }, args) } }
    elseif command_name == Command.RUN then
        steps = { { argv = concat({ "cargo", "run", "--" }, args) } }
    elseif command_name == Command.FETCH then
        local offline = { "env", "CARGO_NET_OFFLINE=false", "cargo" }
        steps = { { argv = concat(offline, { "fetch", "--locked" }), cwd = root } }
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
    return steps
end

local function love2d_steps(root, command_name, args)
    if command_name == Command.RUN then
        local argv = concat({ "love", root }, args)
        return { { argv = argv, needs = { { "love", "brew install --cask love" } } } }
    elseif command_name == Command.TEST or command_name == Command.LINT then
        return make_steps(root, command_name, args)
    elseif command_name == Command.FMT then
        return stylua_steps(root, args)
    end
end

local function lua_steps(root, command_name, args)
    if command_name == Command.FMT then
        return stylua_steps(root, args)
    end
    return make_steps(root, command_name, args)
end

local function godot_steps(root, command_name, args)
    if command_name == Command.RUN then
        local argv = concat({ "godot", "--path", root }, args)
        return { { argv = argv, needs = { { "godot", "brew install --cask godot" } } } }
    end
end

local function node_steps(root, command_name, args)
    if not node_script(root, command_name) then
        return nil, "The package.json has no " .. command_name .. " script."
    end
    local argv = { "npm", "--prefix", root, "run", command_name }
    if #args > 0 then
        argv[#argv + 1] = "--"
    end
    return { { argv = concat(argv, args), needs = { { "npm", "brew install node" } } } }
end

local PLANS = {
    [Kind.RUST] = rust_steps,
    [Kind.LOVE2D] = love2d_steps,
    [Kind.LUA] = lua_steps,
    [Kind.GODOT] = godot_steps,
    [Kind.NODE] = node_steps,
    [Kind.MAKE] = make_steps,
}

local function no_built_in(command_name, kind)
    local subject = kind == Kind.NONE and "an undetected project" or kind .. " projects"
    return "There is no built-in " .. command_name .. " for " .. subject .. "."
end

local function plan(root, kind, command_name, args)
    local build = PLANS[kind]
    local steps, none_line
    if build then
        steps, none_line = build(root, command_name, args)
    end
    return steps, none_line or no_built_in(command_name, kind)
end

---List the command lines a built-in runs, as `dev help <command>` prints them.
---@param root string the project root
---@param kind string the project type, `project.Kind.NONE` for an undetected one
---@param command_name dev.cmd.types.Command the command
---@return string[] lines one command per line, or a single sentence that says why there is none
function M.commands(root, kind, command_name)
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
    local lines = {}
    for _, step in ipairs(all) do
        local words = {}
        for i, word in ipairs(step.argv or {}) do
            words[i] = shell_word(word)
        end
        lines[#lines + 1] = step.label or table.concat(words, " ")
    end
    return lines
end

local function unsupported(command_name, kind)
    dev_command.note(no_built_in(command_name, kind))
    return 1
end

local function probe_fails(step)
    local code = dev_os.run(step.probe.argv, { stdout = "null", stderr = "null" })
    if code == 0 then
        return false
    end
    dev_command.note(step.probe.warning)
    return true
end

local function with_args(steps, args)
    for i = #steps, 1, -1 do
        if steps[i].argv then
            steps[i].argv = concat(steps[i].argv, args)
            return steps
        end
    end
    return steps
end

local function run_step(ctx, step)
    if step.run then
        return step.run(ctx)
    end
    for _, need in ipairs(step.needs or {}) do
        dev_command.need(need[1], need[2])
    end
    if step.probe and probe_fails(step) then
        return 1
    end
    dev_command.show(ctx, step.argv)
    return dev_os.run(step.argv, { cwd = step.cwd }) or 1
end

local function run_steps(ctx, steps)
    for _, step in ipairs(steps) do
        local code = run_step(ctx, step)
        if code ~= 0 then
            return code
        end
    end
    return 0
end

---Run the standard sequence of a command for the detected project type.
---
---1. When a step fails, the run stops and returns its exit code.
---2. A command the type has no built-in for prints the usual message and returns 1.
---3. A fmt with no .lua file to format prints why and returns 0.
---4. A fmt or lint also covers the Luau and Lua under .dev, before the project's own steps.
---5. Scope `dev` runs only the .dev steps and scope `project` only the project's.
---@param ctx dev.Ctx the command's context
---@param args string[] the words that reach the last step verbatim
---@param command_name dev.cmd.types.Command the command
---@param scope string? `dev` or `project` to run one scope, nil for both
---@return integer code 0 when every command passed
function M.run(ctx, command_name, args, scope)
    local dev_scope_steps = scope == Scope.PROJECT and {} or dev_steps(ctx.root, command_name)
    if scope == Scope.DEV then
        if #dev_scope_steps == 0 then
            dev_command.note("No .luau or .lua file lies under .dev. Nothing to do.")
            return 0
        end
        return run_steps(ctx, with_args(dev_scope_steps, args))
    end
    local kind = project.detect_type(ctx.root)
    local steps, reason
    if kind then
        steps, reason = plan(ctx.root, kind, command_name, args)
    end
    if #dev_scope_steps == 0 then
        if not kind or not steps then
            return unsupported(command_name, kind or Kind.NONE)
        end
        if #steps == 0 then
            dev_command.note(reason)
            return 0
        end
        return run_steps(ctx, steps)
    end
    if steps and #steps > 0 then
        return run_steps(ctx, concat(dev_scope_steps, steps))
    end
    if reason then
        dev_command.note(reason)
    end
    return run_steps(ctx, with_args(dev_scope_steps, args))
end

for _, name in pairs(Command) do
    M.COMMANDS[name] = true
end

---Make the run function of a project-type command's spec.
---
---Every word the command does not declare, flags included, and the words after `--` reach the
---last step in the order typed.
---@param command_name dev.cmd.types.Command the command
---@return fun(opts: table, args: { rest: string[]? }, ctx: dev.Ctx): integer run the spec's run
function M.runner(command_name)
    return function(opts, args, ctx)
        local words = concat(args.rest or {}, ctx.passthrough or {})
        return M.run(ctx, command_name, words, opts.only)
    end
end

return M
