--!nonstrict
-- Strict typing is adopted folder by folder
local checks = require("@lib/devrepo/checks")
local command = require("@dev/command")
local floor = require("@lib/devrepo/floor")
local fs = require("@dev/fs")
local lintset = require("@dev/lintset")
local loaded, markdown = pcall(require, "@dev/lintset/markdown")
local os = require("@dev/os")

type Lint = lintset.Lint
type Ctx = lintset.LintProjectCtx

local DOC_COLUMNS = checks.DOC_COLUMNS
local MODULE_LINES = 4000
local FLOOR = "floor types"

local Judges = lintset.Judges

---The cargo tool, which the default features check starts.
local NEED_CARGO: lintset.Need = { binary = "cargo", hint = "Install Rust with rustup." }

---The dev tool, which the floor types check reads the declarations of.
local NEED_DEV: lintset.Need = { binary = "dev", hint = "Install dev and put it on PATH." }

---The luau-analyze tool, which the floor types and luau-analyze checks start.
local NEED_ANALYZE: lintset.Need =
    { binary = "luau-analyze", hint = "Install luau and put it on PATH." }

---The shellcheck tool, which the shellcheck check starts.
local NEED_SHELLCHECK: lintset.Need =
    { binary = "shellcheck", hint = "Install shellcheck and put it on PATH." }

---The shfmt tool, which the shfmt check starts.
local NEED_SHFMT: lintset.Need = { binary = "shfmt", hint = "Install shfmt and put it on PATH." }

---The stylua tool, which the stylua check starts.
local NEED_STYLUA: lintset.Need = { binary = "stylua", hint = "Install stylua and put it on PATH." }

---The selene tool, which the selene check starts.
local NEED_SELENE: lintset.Need = { binary = "selene", hint = "Install selene and put it on PATH." }

---The ast-grep tool, which the ast-grep check starts.
local NEED_AST_GREP: lintset.Need =
    { binary = "ast-grep", hint = "Install ast-grep and put it on PATH." }

local function trim(text: string): string
    return (text:gsub("%s+$", ""))
end

local function outside_dev(files: { string }): { string }
    local kept = {}
    for _, file in ipairs(files) do
        if not file:find("^%.dev/") and not file:find("^%.ci/") then
            kept[#kept + 1] = file
        end
    end
    return kept
end

local function read(root: string, file: string): string
    return fs.read(fs.join(root, file)) or ""
end

---Keep the files that lie at or under a path of the run.
---@param lint the lint run
---@param files the files to narrow, relative to the root
---@return the files the run covers, all of them when it names no path
local function narrowed(lint: Lint, files: { string }): { string }
    local kept = {}
    for _, file in ipairs(files) do
        if lint:covers(file) then
            kept[#kept + 1] = file
        end
    end
    return kept
end

---List the shell scripts the run covers, apart from the ones that open with zsh.
---@param lint the lint run
---@param root the project root
---@return the scripts the shell checks read
---@return the zsh scripts, which no shell check reads
local function shell_scripts(lint: Lint, root: string): ({ string }, { string })
    local scripts, zsh = {}, {}
    for _, file in ipairs(narrowed(lint, checks.shell_files(root))) do
        if checks.first_line(root, file):find("zsh", 1, true) then
            zsh[#zsh + 1] = file
        else
            scripts[#scripts + 1] = file
        end
    end
    return scripts, zsh
end

local function check_shellcheck(lint: Lint, ctx: Ctx)
    local scripts, zsh = shell_scripts(lint, ctx.root)
    for _, file in ipairs(zsh) do
        command.say(`  skip {file} (zsh)`)
    end
    if not lint:have("shellcheck", NEED_SHELLCHECK.hint, "shellcheck") then
        return
    end
    for _, file in ipairs(scripts) do
        local argv = { "shellcheck", "-x", "-P", "SCRIPTDIR" }
        if not checks.first_line(ctx.root, file):find("bash", 1, true) then
            argv[#argv + 1] = "-s"
            argv[#argv + 1] = "sh"
        end
        argv[#argv + 1] = file
        lint:check("shellcheck", argv)
    end
end

local function check_shfmt(lint: Lint, ctx: Ctx)
    if not lint:have("shfmt", NEED_SHFMT.hint, "shfmt") then
        return
    end
    for _, file in ipairs((shell_scripts(lint, ctx.root))) do
        lint:check("shfmt", { "shfmt", "-i", "4", "-d", file })
    end
end

local function check_shell_comment_spacing(lint: Lint, ctx: Ctx)
    for _, file in ipairs((shell_scripts(lint, ctx.root))) do
        if not file:find("%.sh$") then
            lint:comment_spacing(file, "#")
        end
    end
end

local function check_bats(lint: Lint, ctx: Ctx)
    lint:step("bats assertions")
    for _, file in ipairs(narrowed(lint, checks.bats_files(ctx.root))) do
        for _, number in ipairs(checks.bare_assertions(read(ctx.root, file))) do
            lint:fail(
                "bats assertions",
                `{file}:{number}: a bare [[ ]] assertion never fails a test under bash 3.2, append || false`
            )
        end
    end
end

local function check_docs(lint: Lint, ctx: Ctx)
    lint:step("doc width")
    if not loaded then
        command.say("  Skipped the doc width check. This dev has no `@dev/lintset/markdown`.")
        return
    end
    for _, file in ipairs(narrowed(lint, checks.doc_files(ctx.root))) do
        if markdown.skipped(ctx.root, file) then
            continue
        end
        for _, number in ipairs(markdown.long_lines(read(ctx.root, file), DOC_COLUMNS)) do
            lint:fail(
                "doc width",
                `{file}:{number}: line wider than {DOC_COLUMNS} columns, wrap it`
            )
        end
    end
end

local function check_stylua_extra(lint: Lint, ctx: Ctx)
    local extra = outside_dev(narrowed(lint, checks.lua_files(ctx.root)))
    if #extra > 0 and lint:have("stylua", NEED_STYLUA.hint) then
        lint:check(
            "stylua",
            lintset.with_files({ "stylua", "--check", "--config-path", "stylua.toml" }, extra)
        )
    end
end

local function check_luau_analyze_extra(lint: Lint, ctx: Ctx)
    lint:luau_analyze(outside_dev(narrowed(lint, checks.lua_files(ctx.root))))
end

local function check_selene_ci(lint: Lint, ctx: Ctx)
    local ci_files = narrowed(lint, checks.ci_files(ctx.root))
    if #ci_files > 0 and lint:have("selene", NEED_SELENE.hint) then
        local prefix = { "selene", "--no-exclude", "--config", ".ci/selene.toml" }
        lint:check("selene", lintset.with_files(prefix, ci_files))
    end
end

local function check_ast_grep_ci(lint: Lint, ctx: Ctx)
    local ci_files = narrowed(lint, checks.ci_files(ctx.root))
    if #ci_files > 0 and lint:have("ast-grep", NEED_AST_GREP.hint, "ast-grep lua") then
        lint:check(
            "ast-grep lua",
            lintset.with_files({ "ast-grep", "scan", "--config", "sgconfig.yml" }, ci_files)
        )
    end
end

local function check_comment_runs(lint: Lint, ctx: Ctx)
    lint:step("luau comment runs")
    for _, file in ipairs(narrowed(lint, checks.lua_files(ctx.root))) do
        for _, run in ipairs(lintset.runs(read(ctx.root, file), "--")) do
            lint:fail(
                "luau comment runs",
                `{file}:{run.line}: {run.count} consecutive comment lines, restructure the code or shrink the comment`
            )
        end
    end
end

local function check_comment_width(lint: Lint, ctx: Ctx)
    lint:step("luau comment width")
    for _, file in ipairs(narrowed(lint, checks.lua_files(ctx.root))) do
        lint:comment_width(file)
    end
end

---Write the files into the temporary project, each under its own relative path.
---@param tmp the temporary project
---@param files the file text keyed by relative path
---@return why a write failed, nil when all were written
local function write_floor_files(tmp: string, files: { [string]: string }): string?
    local paths = {}
    for path in pairs(files) do
        paths[#paths + 1] = path
    end
    table.sort(paths)
    for _, path in ipairs(paths) do
        local target = fs.join(tmp, path)
        local ok, why = fs.mkdir(fs.dirname(target), { parents = true })
        if ok then
            ok, why = fs.write(target, files[path])
        end
        if not ok then
            return `{path}: {why}`
        end
    end
    return nil
end

---Run luau-analyze with the old solver in the temporary project.
---@param tmp the temporary project, which is the working directory
---@param files the files to check, relative to it
---@return the findings outside the declarations folder, nil when luau-analyze did not run
---@return the output of a run that gave no finding and still failed
local function analyze_floor(tmp: string, files: { string }): ({ any }?, string?)
    local argv = lintset.with_files({ "luau-analyze", "--solver=old" }, files)
    local out, code = os.capture(argv, { cwd = tmp, stderr = "stdout" })
    if code ~= 0 and not out:find("%(%d+,%d+%): ") then
        return nil, out
    end
    return floor.findings(out, tmp), nil
end

---Check the files of the temporary project against the declarations the floor dev wrote.
---@param lint the lint run
---@param tmp the temporary project
---@param version what `dev --version` printed
---@param plan the files to require, copy and analyse, as `floor.plan` gives them
local function check_floor_files(lint: Lint, tmp: string, version: string, plan: any)
    -- Have the dev on PATH write its declarations into a project with no repo file in it
    local bare = {
        [".luaurc"] = floor.LUAURC,
        [`.dev/commands/{floor.COMMAND}.luau`] = floor.COMMAND_FILE,
        ["probe.luau"] = floor.PROBE,
    }
    local why = write_floor_files(tmp, bare)
    if why then
        lint:fail(FLOOR, `The temporary project could not be written: {why}.`)
        return
    end
    local out, code = os.capture({ "dev", floor.COMMAND }, { cwd = tmp, stderr = "stdout" })
    if code ~= 0 then
        lint:fail(
            FLOOR,
            `The declarations of {version} were not written, its command failed: {trim(out)}`
        )
        return
    end

    -- Prove luau-analyze accepts the old solver and the alias reaches the declarations
    local probe, rejected = analyze_floor(tmp, { "probe.luau" })
    if not probe then
        lint:fail(FLOOR, `The luau-analyze tool rejects --solver=old: {trim(rejected)}`)
        return
    end
    if #probe > 0 then
        lint:fail(
            FLOOR,
            `The dev alias does not reach the declarations of {version}: {probe[1].message}`
        )
        return
    end

    -- Check each @dev require against the modules the floor holds
    local types = fs.join(tmp, floor.TYPES)
    local function has(name: string): boolean
        return fs.is_file(fs.join(types, `{name}.luau`))
            or fs.is_file(fs.join(types, name, "init.luau"))
    end
    for _, found in ipairs(floor.missing_modules(plan.required, has)) do
        lint:fail(
            FLOOR,
            `{found.file}:{found.line}: require("@dev/{found.name}") names a module that `
                .. `{version} does not have`
        )
    end

    -- Type-check the copies, which read every strict file as nonstrict
    local copied = write_floor_files(tmp, plan.copies)
    if copied then
        lint:fail(FLOOR, `The temporary project could not be written: {copied}.`)
        return
    end
    local findings, failed = analyze_floor(tmp, plan.analyzed)
    if not findings then
        lint:fail(FLOOR, `The luau-analyze tool rejects --solver=old: {trim(failed)}`)
        return
    end
    for _, found in ipairs(findings) do
        lint:fail(FLOOR, `{found.file}:{found.line}: {found.message} (floor {version})`)
    end
end

---Check the `.dev` files that run under a dev installed elsewhere against the declarations of the
---dev on PATH, which on ci is the release the hub pins.
---@param lint the lint run
---@param ctx the project ctx
local function check_floor_types(lint: Lint, ctx: Ctx)
    -- Leave a report run alone
    if lint.report then
        return
    end
    lint:step(FLOOR)
    if not lint:have("luau-analyze", NEED_ANALYZE.hint, FLOOR) then
        return
    end
    if not os.which("dev") then
        lint:fail(FLOOR, "No dev is on PATH, so the floor of the .dev files cannot be read.")
        return
    end

    -- Collect the files the floor step reads, the commands and helpers a path names
    local root = ctx.root
    local commands = narrowed(lint, checks.find(root, { ".dev/commands" }, { "*.luau" }))
    local helpers = narrowed(lint, checks.find(root, { ".dev/helpers" }, { "*.luau" }))
    local libs = checks.find(root, { ".dev/lib" }, { "*.luau" })
    local plan = floor.plan(commands, helpers, libs, function(path: string): string?
        return fs.read(fs.join(root, path))
    end)
    if #plan.analyzed == 0 then
        return
    end

    -- Read the version of the floor
    local version = trim((os.capture({ "dev", "--version" }, { stderr = "null" })))
    command.say(`  checking {#plan.analyzed} files against {version}`)

    -- Run the check in a project outside the repo
    local tmp, why = fs.mktemp({ prefix = "dev-floor-", dir = true })
    if not tmp then
        lint:fail(FLOOR, `The temporary project could not be made: {why}.`)
        return
    end
    check_floor_files(lint, tmp, version, plan)
    fs.remove(tmp, { recursive = true })
end

---Fail a dev module whose first line is not the strict mode line.
---@param lint the lint run
---@param ctx the project ctx
local function check_strict_modules(lint: Lint, ctx: Ctx)
    lint:step("strict modules")
    for _, file in ipairs(narrowed(lint, checks.find(ctx.root, { "luau/dev" }, { "*.luau" }))) do
        if checks.first_line(ctx.root, file) ~= "--!strict" then
            lint:fail(
                "strict modules",
                `{file}:1: a dev module opens with --!strict, add it as the first line`
            )
        end
    end
end

---Fail a dev module past the line count that keeps luau-analyze clear of its type budget.
---@param lint the lint run
---@param ctx the project ctx
local function check_module_size(lint: Lint, ctx: Ctx)
    lint:step("module size")
    for _, file in ipairs(narrowed(lint, checks.find(ctx.root, { "luau/dev" }, { "*.luau" }))) do
        local _, count = read(ctx.root, file):gsub("\n", "")
        if count > MODULE_LINES then
            lint:fail(
                "module size",
                `{file}: {count} lines, past the {MODULE_LINES} a dev module may hold,`
                    .. " move a cohesive part to a sibling module"
            )
        end
    end
end

---Fail when the default build's dependency tree holds a crate only a feature may pull in.
---@param lint the lint run
---@param ctx the project ctx
local function check_default_features(lint: Lint, ctx: Ctx)
    local root = ctx.root
    if not fs.is_file(fs.join(root, "Cargo.toml")) then
        return
    end
    lint:step("default features")
    local tree, code = os.capture(
        { "cargo", "tree", "--locked", "--prefix", "none" },
        { cwd = root, stderr = "null" }
    )
    if code ~= 0 then
        lint:fail("default features", `cargo tree failed with status {code}`)
        return
    end
    if checks.lists_crate(tree, "syntect") then
        lint:fail(
            "default features",
            "the default build depends on syntect, which only the highlight feature may pull in"
        )
    end
end

return {
    {
        word = "default-features",
        category = "rust",
        judges = Judges.TREE,
        description = "Refuse a crate in the default build that only a feature may pull in",
        run = check_default_features,
        needs = { NEED_CARGO },
    },
    {
        word = "floor-types",
        category = "lua",
        judges = Judges.FILES,
        globs = { "*.luau" },
        description = "Type check the .dev files that run under the pinned dev "
            .. "against the declarations of that dev",
        run = check_floor_types,
        needs = { NEED_ANALYZE, NEED_DEV },
    },
    {
        word = "shellcheck",
        category = "shell",
        judges = Judges.FILES,
        globs = { "*" },
        description = "Run shellcheck over the bash scripts",
        run = check_shellcheck,
        needs = { NEED_SHELLCHECK },
    },
    {
        word = "shfmt",
        category = "shell",
        judges = Judges.FILES,
        globs = { "*" },
        description = "Check the bash scripts against shfmt with four spaces",
        run = check_shfmt,
        needs = { NEED_SHFMT },
    },
    {
        word = "shell-comment-spacing",
        category = "shell",
        judges = Judges.FILES,
        globs = { "*" },
        description = "Require a blank line above a full-line comment that follows code "
            .. "in a script with no .sh name",
        run = check_shell_comment_spacing,
    },
    {
        word = "bats-assertions",
        category = "shell",
        judges = Judges.FILES,
        globs = { "*.bats" },
        description = "Refuse a bare [[ ]] assertion in a bats file, which never fails a test",
        run = check_bats,
    },
    {
        word = "doc-width",
        category = "docs",
        judges = Judges.FILES,
        globs = { "*.md" },
        description = "Refuse a doc line wider than the width that dev fmt reflows to",
        run = check_docs,
    },
    {
        word = "stylua-extra",
        category = "lua",
        judges = Judges.FILES,
        globs = { "*.luau" },
        description = "Check the Luau outside .dev and .ci against stylua",
        run = check_stylua_extra,
        needs = { NEED_STYLUA },
    },
    {
        word = "luau-analyze-extra",
        category = "lua",
        judges = Judges.FILES,
        globs = { "*.luau" },
        description = "Type check the Luau outside .dev and .ci with luau-analyze",
        run = check_luau_analyze_extra,
        needs = { NEED_ANALYZE },
    },
    {
        word = "selene-ci",
        category = "lua",
        judges = Judges.FILES,
        globs = { "*.lua" },
        description = "Lint the ci pipelines with selene",
        run = check_selene_ci,
        needs = { NEED_SELENE },
    },
    {
        word = "ast-grep-ci",
        category = "lua",
        judges = Judges.FILES,
        globs = { "*.lua" },
        description = "Scan the ci pipelines with the ast-grep rules",
        run = check_ast_grep_ci,
        needs = { NEED_AST_GREP },
    },
    {
        word = "luau-comment-runs",
        category = "lua",
        judges = Judges.FILES,
        globs = { "*.luau" },
        description = "Refuse a run of three comment lines in the Luau files",
        run = check_comment_runs,
    },
    {
        word = "luau-comment-width",
        category = "lua",
        judges = Judges.FILES,
        globs = { "*.luau" },
        description = "Refuse a comment wider than the limit in the Luau files",
        run = check_comment_width,
    },
    {
        word = "strict-modules",
        category = "lua",
        judges = Judges.FILES,
        globs = { "*.luau" },
        description = "Require --!strict as the first line of each dev module",
        run = check_strict_modules,
    },
    {
        word = "module-size",
        category = "lua",
        judges = Judges.FILES,
        globs = { "*.luau" },
        description = "Refuse a dev module past the line count that keeps luau-analyze in budget",
        run = check_module_size,
    },
}
