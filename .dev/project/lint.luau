--!nonstrict
-- Strict typing is adopted folder by folder
local checks = require("@lib/devrepo/checks")
local command = require("@dev/command")
local fs = require("@dev/fs")
local lintset = require("@dev/lintset")
local os = require("@dev/os")

type Lint = lintset.Lint
type Ctx = lintset.LintProjectCtx

local DOC_COLUMNS = 80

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

local function check_shell(lint: Lint, root: string)
    local shfmt = lint:have("shfmt", "Install shfmt and put it on PATH.", "shfmt")
    local shellcheck =
        lint:have("shellcheck", "Install shellcheck and put it on PATH.", "shellcheck")
    for _, file in ipairs(checks.shell_files(root)) do
        local head = checks.first_line(root, file)
        if head:find("zsh", 1, true) then
            command.say(`  skip {file} (zsh)`)
        else
            if shellcheck then
                local argv = { "shellcheck", "-x", "-P", "SCRIPTDIR" }
                if not head:find("bash", 1, true) then
                    argv[#argv + 1] = "-s"
                    argv[#argv + 1] = "sh"
                end
                argv[#argv + 1] = file
                lint:check("shellcheck", argv)
            end
            if shfmt then
                lint:check("shfmt", { "shfmt", "-i", "4", "-d", file })
            end
            if not file:find("%.sh$") then
                lint:comment_spacing(file, "#")
            end
        end
    end
end

local function check_bats(lint: Lint, root: string)
    lint:step("bats assertions")
    for _, file in ipairs(checks.bats_files(root)) do
        for _, number in ipairs(checks.bare_assertions(read(root, file))) do
            lint:fail(
                "bats assertions",
                `{file}:{number}: a bare [[ ]] assertion never fails a test under bash 3.2, append || false`
            )
        end
    end
end

local function synced_files(root: string): { [string]: boolean }
    local synced = {}
    for _, base in ipairs(checks.find(root, { ".dev/sync-base" }, { "*.base" })) do
        synced[base:gsub("^%.dev/sync%-base/", ""):gsub("%.base$", "")] = true
    end
    return synced
end

local function check_docs(lint: Lint, root: string)
    lint:step("doc width")
    local synced = synced_files(root)
    for _, file in ipairs(checks.doc_files(root)) do
        if synced[file] or file:find("^docs/commands/") then
            continue
        end
        for _, number in ipairs(checks.long_lines(read(root, file), DOC_COLUMNS)) do
            lint:fail(
                "doc width",
                `{file}:{number}: line wider than {DOC_COLUMNS} columns, wrap it`
            )
        end
    end
end

local function check_lua(lint: Lint, root: string)
    -- Check the Luau outside .dev and .ci, which the template never reads
    local files = checks.lua_files(root)
    local extra = outside_dev(files)
    if #extra > 0 and lint:have("stylua", "Install stylua and put it on PATH.") then
        lint:check(
            "stylua",
            lintset.with_files({ "stylua", "--check", "--config-path", "stylua.toml" }, extra)
        )
    end
    lint:luau_analyze(extra)

    -- Lint the ci pipelines, which are Lua that selene and ast-grep read and the template skips
    local ci_files = checks.ci_files(root)
    if #ci_files > 0 then
        if lint:have("selene", "Install selene and put it on PATH.") then
            local prefix = { "selene", "--no-exclude", "--config", "selene.toml" }
            lint:check("selene", lintset.with_files(prefix, ci_files))
        end
        if lint:have("ast-grep", "Install ast-grep and put it on PATH.", "ast-grep lua") then
            lint:check(
                "ast-grep lua",
                lintset.with_files({ "ast-grep", "scan", "--config", "sgconfig.yml" }, ci_files)
            )
        end
    end

    -- Fail a run of three comment lines, where the template fails at seven, and cap their width
    lint:step("luau comments")
    for _, file in ipairs(files) do
        for _, run in ipairs(lintset.runs(read(root, file), "--")) do
            lint:fail(
                "luau comments",
                `{file}:{run.line}: {run.count} consecutive comment lines, restructure the code or shrink the comment`
            )
        end
        lint:comment_width(file)
    end
end

---Fail a dev module whose first line is not the strict mode line.
---@param lint the lint run
---@param root the project root
local function check_strict_modules(lint: Lint, root: string)
    lint:step("strict modules")
    for _, file in ipairs(checks.find(root, { "luau/dev" }, { "*.luau" })) do
        if checks.first_line(root, file) ~= "--!strict" then
            lint:fail(
                "strict modules",
                `{file}:1: a dev module opens with --!strict, add it as the first line`
            )
        end
    end
end

---Fail a Luau doc summary that does not end in a period.
---@param lint the lint run
---@param root the project root
local function check_summaries(lint: Lint, root: string)
    lint:step("luau summaries")
    local hidden = lint.skip_hidden
    lint.skip_hidden = true
    local _, luau_files = lintset.split_lua(lint:all_lua())
    lint.skip_hidden = hidden
    for _, file in ipairs(luau_files) do
        for _, number in ipairs(lintset.summaries(read(root, file))) do
            lint:fail(
                "luau summaries",
                `{file}:{number}: a doc summary must end in a period, add one`
            )
        end
    end
end

---Fail when the default build's dependency tree holds a crate only a feature may pull in.
---@param lint the lint run
---@param root the project root
local function check_default_features(lint: Lint, root: string)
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

return function(lint: Lint, ctx: Ctx)
    local root = ctx.root
    check_default_features(lint, root)
    check_shell(lint, root)
    check_bats(lint, root)
    check_docs(lint, root)
    check_lua(lint, root)
    check_strict_modules(lint, root)
    check_summaries(lint, root)
end
