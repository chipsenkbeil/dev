--!nonstrict
-- Strict typing is adopted folder by folder
local checks = require("@lib/devrepo/checks")
local dev_command = require("@dev/command")
local fs = require("@dev/fs")
local lintset = require("@dev/lintset")

type Lint = lintset.Lint
type Ctx = lintset.Ctx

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
    local shfmt = lint:have("shfmt", "brew install shfmt", "shfmt")
    local shellcheck = lint:have("shellcheck", "brew install shellcheck", "shellcheck")
    for _, file in ipairs(checks.shell_files(root)) do
        local head = checks.first_line(root, file)
        if head:find("zsh", 1, true) then
            dev_command.say(`  skip {file} (zsh)`)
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
    for _, base in ipairs(checks.find(root, { ".dev/sync-base" }, { "-name", "*.base" })) do
        synced[base:gsub("^%.dev/sync%-base/", ""):gsub("%.base$", "")] = true
    end
    return synced
end

local function check_docs(lint: Lint, root: string)
    lint:step("doc width")
    local synced = synced_files(root)
    for _, file in ipairs(checks.doc_files(root)) do
        if synced[file] then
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
    if #extra > 0 and lint:have("stylua", "brew install stylua") then
        lint:check(
            "stylua",
            lintset.with_files({ "stylua", "--check", "--config-path", "stylua.toml" }, extra)
        )
    end
    lint:luau_analyze(extra)

    -- Lint the ci pipelines, which are Lua that selene and ast-grep read and the template skips
    local ci_files = checks.ci_files(root)
    if #ci_files > 0 then
        if lint:have("selene", "brew install selene") then
            local prefix = { "selene", "--no-exclude", "--config", "selene.toml" }
            lint:check("selene", lintset.with_files(prefix, ci_files))
        end
        if lint:have("ast-grep", "brew install ast-grep", "ast-grep lua") then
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

    -- Fail a fixture entry that ends in a newline, since the joiner supplies the break
    lint:step("concat fixtures")
    for _, file in ipairs(checks.test_files(root)) do
        for _, number in ipairs(checks.newline_entries(read(root, file))) do
            lint:fail(
                "concat fixtures",
                `{file}:{number}: a table.concat fixture entry ends in a newline, drop it and pass "\\n" as the joiner`
            )
        end
    end
end

return function(lint: Lint, ctx: Ctx)
    local root = ctx.root
    check_shell(lint, root)
    check_bats(lint, root)
    check_docs(lint, root)
    check_lua(lint, root)
end
