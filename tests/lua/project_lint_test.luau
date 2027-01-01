--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local lintset = require("@dev/lintset")
local rust = require("@dev/lintset/rust")
local support = require("./support")

local REPO = arg[0]:match("^(.*)/tests/lua/") or "."

---The words of the project checks, in the order the module lists them.
local WORDS = {
    "default-features",
    "floor-types",
    "shellcheck",
    "shfmt",
    "shell-comment-spacing",
    "bats-assertions",
    "doc-width",
    "stylua-extra",
    "luau-analyze-extra",
    "selene-ci",
    "ast-grep-ci",
    "luau-comment-runs",
    "luau-comment-width",
    "strict-modules",
    "module-size",
}

---The categories a project check may name.
local CATEGORIES = { rust = true, shell = true, lua = true, docs = true }

---The binaries each tool check declares, by word.
local TOOLS = {
    ["default-features"] = { "cargo" },
    ["floor-types"] = { "luau-analyze", "dev" },
    ["shellcheck"] = { "shellcheck" },
    ["shfmt"] = { "shfmt" },
    ["stylua-extra"] = { "stylua" },
    ["luau-analyze-extra"] = { "luau-analyze" },
    ["selene-ci"] = { "selene" },
    ["ast-grep-ci"] = { "ast-grep" },
}

local function project_module()
    local module = lintset.lint_module(REPO)
    ok(type(module) == "table", "the project module returns no list of checks")
    return module
end

test("this repo declares each project lint step as a check", function()
    -- Load the module the repo returns
    local module = project_module()

    -- Expect every step to be a check with its word, category and what it judges
    local words = {}
    for _, check in ipairs(module) do
        words[#words + 1] = check.word
        ok(CATEGORIES[check.category], `{check.word} has the category {check.category}`)
        eq(type(check.description), "string")
        eq(check.judges, if check.word == "default-features" then "tree" else "files")
        eq(check.judges == "files", check.globs ~= nil and #check.globs > 0)
    end
    eq(words, WORDS)

    -- Expect the words to join the table of the Rust set without a repeat
    local joined = lintset.join_checks(rust.checks(), rust.project_checks(module))
    eq(#joined, #rust.checks() + #WORDS)
end)

test("the in process project checks declare no tool", function()
    -- Collect the checks the tool table lacks, each with no needs
    local none = {}
    for _, check in ipairs(project_module()) do
        if TOOLS[check.word] == nil then
            none[#none + 1] = check.word
            eq(check.needs, nil)
        end
    end

    -- Expect exactly the steps that run in process
    eq(none, {
        "shell-comment-spacing",
        "bats-assertions",
        "doc-width",
        "luau-comment-runs",
        "luau-comment-width",
        "strict-modules",
        "module-size",
    })
end)

test("each tool project check declares the tools it starts", function()
    for _, check in ipairs(project_module()) do
        local binaries = {}
        for _, need in ipairs(check.needs or {}) do
            binaries[#binaries + 1] = need.binary
            ok(need.hint ~= "", `{check.word} has no hint for {need.binary}`)
        end
        eq(binaries, TOOLS[check.word] or {})
    end
end)

---Lint a project that holds the repo's own project module and the files given.
---@param files the text of the project files by path
---@param args the words and paths after `dev lint`
---@return the output
---@return the exit code
local function lint_project(files: { [string]: string }, args: { string }): (string, number)
    -- Lay out the project with the repo's module and the libraries it requires
    local laid = {
        [".dev/commands/lint.luau"] = table.concat({
            "--!strict",
            'return require("@dev/lintset/rust").lint()',
            "",
        }, "\n"),
        ["Cargo.toml"] = table.concat({
            "[package]",
            'name = "demo"',
            'version = "0.1.0"',
            'edition = "2024"',
            "publish = false",
            "",
        }, "\n"),
    }
    for _, name in ipairs({
        ".luaurc",
        ".dev/project/lint.luau",
        ".dev/lib/devrepo/checks.luau",
        ".dev/lib/devrepo/floor.luau",
    }) do
        laid[name] = assert(fs.read(`{REPO}/{name}`))
    end
    for name, text in pairs(files) do
        laid[name] = text
    end

    -- Run lint and clean up
    local root = support.sandbox(laid, {})
    local command = { "lint" }
    for _, word in ipairs(args) do
        command[#command + 1] = word
    end
    local out, code = support.dev(root, command)
    fs.remove(root, { recursive = true })
    return out, code
end

test("the doc width check reads a named file alone", function()
    -- Lint the whole tree, then the word with one path, then a path to a clean doc
    local wide = ("word "):rep(20)
    local docs = {
        ["docs/a.md"] = `# a\n\n{wide}\n`,
        ["docs/b.md"] = `# b\n\n{wide}\n`,
        ["docs/c.md"] = "# c\n\nshort\n",
    }
    local all, all_code = lint_project(docs, { "--only", "doc-width" })
    local one, one_code = lint_project(docs, { "--only", "doc-width", "docs/a.md" })
    local clean, clean_code = lint_project(docs, { "--only", "doc-width", "docs/c.md" })

    -- Expect the path to leave the other docs unread
    eq(all_code, 1)
    ok(all:find("docs/a.md:3: line wider than 80 columns", 1, true), all)
    ok(all:find("docs/b.md:3: line wider than 80 columns", 1, true), all)
    eq(one_code, 1)
    ok(one:find("docs/a.md:3: line wider than 80 columns", 1, true), one)
    ok(not one:find("docs/b.md", 1, true), one)
    eq(clean_code, 0)
    ok(not clean:find("line wider", 1, true), clean)
end)

test("the strict modules check reads a named module alone", function()
    local modules = {
        ["luau/dev/a.luau"] = "return {}\n",
        ["luau/dev/b.luau"] = "return {}\n",
    }
    local out, code = lint_project(modules, { "--only", "strict-modules", "luau/dev/a.luau" })

    eq(code, 1)
    ok(out:find("luau/dev/a.luau:1: a dev module opens with --!strict", 1, true), out)
    ok(not out:find("luau/dev/b.luau", 1, true), out)
end)

test("the module size check reads a named module alone", function()
    local big = `--!strict\n{("\n"):rep(4001)}`
    local out, code = lint_project(
        { ["luau/dev/a.luau"] = big, ["luau/dev/b.luau"] = big },
        { "--only", "module-size", "luau/dev/a.luau" }
    )

    eq(code, 1)
    ok(out:find("luau/dev/a.luau: 4002 lines, past the 4000", 1, true), out)
    ok(not out:find("luau/dev/b.luau", 1, true), out)
end)

test("the shfmt check reads a named script alone", function()
    if not support.has_tool("shfmt") then
        return
    end
    local drifted = "#!/usr/bin/env bash\nif true; then\n  echo drifted\nfi\n"
    local scripts = { ["scripts/a.sh"] = drifted, ["scripts/b.sh"] = drifted }
    local out, code = lint_project(scripts, { "--only", "shfmt", "scripts/a.sh" })

    eq(code, 1)
    ok(out:find("scripts/a.sh", 1, true), out)
    ok(not out:find("scripts/b.sh", 1, true), out)
end)

test("the floor types check leaves out a path that names no command or helper", function()
    -- Leave the test out on a machine that lacks a tool the check starts
    if not (support.has_tool("luau-analyze") and support.has_tool("dev")) then
        return
    end

    -- Lay out a helper, then lint a path that leaves it out and a path that names it
    local files = {
        ["luau/dev/x.luau"] = "--!strict\nreturn {}\n",
        [".dev/helpers/h.luau"] = "--!nonstrict\nreturn {}\n",
    }
    local out, code = lint_project(files, { "--only", "floor-types", "luau/dev/x.luau" })
    local named = lint_project(files, { "--only", "floor-types", ".dev/helpers/h.luau" })

    -- Expect the helper to be read only when the path names it
    eq(code, 0)
    ok(not out:find("checking", 1, true), out)
    ok(named:find("checking 1 files", 1, true), named)
end)
