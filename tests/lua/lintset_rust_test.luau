--!nonstrict
-- Strict typing is adopted folder by folder.
local testing = require("@dev/testing")
local test, eq, ok = testing.test, testing.eq, testing.ok
local fs = require("@dev/fs")
local os = require("@dev/os")
local lintset = require("@dev/lintset")
local rust = require("@dev/lintset/rust")
local support = require("./support")

local SKIPS = {
    "--skip",
    "fmt",
    "--skip",
    "stylua",
    "--skip",
    "luau-analyze",
    "--skip",
    "clippy",
    "--skip",
    "ast-grep",
    "--skip",
    "sort",
    "--skip",
    "deny",
}

local function script(name: string): string
    return table.concat({ "--!strict", `return require("@dev/lintset/rust").{name}()`, "" }, "\n")
end

local function manifest(edition: string): string
    return table.concat({
        "[package]",
        'name = "demo"',
        'version = "0.1.0"',
        `edition = "{edition}"`,
        "publish = false",
        "",
    }, "\n")
end

local function lines(...: string): string
    return table.concat({ ... }, "\n")
end

local function lint_args(keep: string?): { string }
    local args = { "lint" }
    for index, word in ipairs(SKIPS) do
        if keep == nil or (word ~= keep and SKIPS[index + 1] ~= keep) then
            args[#args + 1] = word
        end
    end
    return args
end

local function contains(text: string, part: string)
    ok(text:find(part, 1, true), `missing {part} in {text}`)
end

-- Lint a project with a stylua stub that prints `reported`, and a pin file when `pin` is set
local function lint_with_stylua(pin: string?, reported: string): (string, number)
    -- Lay out the project, with the pin file only when asked for
    local files = {
        [".dev/commands/lint.luau"] = script("lint"),
        ["Cargo.toml"] = manifest("2024"),
    }
    if pin then
        files[".dev/stylua-version"] = `{pin}\n`
    end
    local root = support.sandbox(files, {})

    -- Put the stylua stub on the sandbox's PATH
    assert(fs.write(root .. "/bin/stylua", lines("#!/bin/sh", `echo "{reported}"`, "")))
    assert(os.run({ "chmod", "755", root .. "/bin/stylua" }) == 0, "chmod failed")

    -- Run lint with the stylua check kept
    local out, code = support.dev(root, lint_args("stylua"))
    fs.remove(root, { recursive = true })
    return out, code
end

test("lint fails a wrong edition, a derive list out of order and a bare doc summary", function()
    local root = support.sandbox({
        [".dev/commands/lint.luau"] = script("lint"),
        ["Cargo.toml"] = manifest("2021"),
        ["src/lib.rs"] = lines("#[derive(Debug, Clone)]", "pub struct A;", ""),
        ["src/doc.luau"] = lines("---Add a thing", "local function add() end", ""),
    }, {})

    local out, code = support.dev(root, lint_args())
    fs.remove(root, { recursive = true })
    eq(code, 1)
    contains(out, "Cargo.toml: edition is '2021', want 2024")
    contains(out, "src/lib.rs:1: derive list out of order")
    contains(out, "src/doc.luau:1: a doc summary must end in a period, add one")
    contains(out, "These checks failed: manifests, derive order, luau summaries.")
end)

test("lint passes a project whose edition, derive list and doc summary are right", function()
    local root = support.sandbox({
        [".dev/commands/lint.luau"] = script("lint"),
        ["Cargo.toml"] = manifest("2024"),
        ["src/lib.rs"] = lines("#[derive(Clone, Debug)]", "pub struct A;", ""),
        ["src/doc.luau"] = lines("---Add a thing.", "local function add() end", ""),
    }, {})

    local out, code = support.dev(root, lint_args())
    fs.remove(root, { recursive = true })
    eq(code, 0)
    ok(not out:find("These checks failed", 1, true), out)
end)

test("the stylua check fails on a version other than the pin", function()
    local out, code = lint_with_stylua("2.7.0", "stylua 2.6.0")
    eq(code, 1)
    contains(out, "The installed stylua is 2.6.0, but `.dev/stylua-version` pins 2.7.0.")
    contains(out, "These checks failed: stylua.")
end)

test("the stylua check passes on the pinned version", function()
    local out, code = lint_with_stylua("2.7.0", "stylua 2.7.0")
    eq(code, 0)
    ok(not out:find("pins 2.7.0", 1, true), out)
end)

test("the stylua check fails when stylua prints no version", function()
    local out, code = lint_with_stylua("2.7.0", "no version here")
    eq(code, 1)
    contains(out, "The installed stylua has an unknown version")
end)

test("the stylua check passes when the repo pins no version", function()
    local out, code = lint_with_stylua(nil, "stylua 1.0.0")
    eq(code, 0)
    ok(not out:find("pins", 1, true), out)
end)

test("fmt adds the summary period outside hidden folders and drops a one-liner period", function()
    local bare = lines("---Add a thing", "local function add() end", "")
    local root = support.sandbox({
        [".dev/commands/fmt.luau"] = script("fmt"),
        [".dev/rust-nightly"] = "nightly-2026-01-01\n",
        ["src/lib.rs"] = lines("// say it.", "fn a() {}", ""),
        ["src/doc.luau"] = bare,
        [".hidden/bad.luau"] = bare,
    }, { "cargo", "stylua" })

    local out, code = support.dev(root, { "fmt" })
    local rust = fs.read(root .. "/src/lib.rs")
    local luau = fs.read(root .. "/src/doc.luau")
    local hidden = fs.read(root .. "/.hidden/bad.luau")
    fs.remove(root, { recursive = true })
    eq(code, 0)
    contains(out, "cargo +nightly-2026-01-01 fmt")
    contains(out, "stylua --config-path stylua.toml")
    eq(rust, lines("// say it", "fn a() {}", ""))
    eq(luau, lines("---Add a thing.", "local function add() end", ""))
    eq(hidden, bare)
end)

test("fmt gives the reason when a Luau file cannot be read", function()
    if os.capture({ "id", "-u" }):match("^0") then
        print("skip - root reads every file")
        return
    end
    local root = support.sandbox({
        [".dev/commands/fmt.luau"] = script("fmt"),
        [".dev/rust-nightly"] = "nightly-2026-01-01\n",
        ["src/doc.luau"] = lines("---Add a thing", "local function add() end", ""),
    }, { "cargo", "stylua" })
    assert(os.run({ "chmod", "000", root .. "/src/doc.luau" }) == 0, "chmod failed")

    local out, code = support.dev(root, { "fmt" })
    fs.remove(root, { recursive = true })
    eq(code, 1)
    contains(out, "src/doc.luau")
end)

test("fmt fails when the pinned nightly file is missing", function()
    local root = support.sandbox({ [".dev/commands/fmt.luau"] = script("fmt") }, { "cargo" })

    local out, code = support.dev(root, { "fmt" })
    fs.remove(root, { recursive = true })
    eq(code, 1)
    contains(out, "The `.dev/rust-nightly` file is missing or empty.")
end)

test("a script can replace a field of the spec the module builds", function()
    local call = 'return require("@dev/lintset/rust").fmt({ summary = "Format it my way" })'
    local root = support.sandbox({
        [".dev/commands/fmt.luau"] = lines("--!strict", call, ""),
    }, {})

    local out, code = support.dev(root, { "fmt", "--help" })
    fs.remove(root, { recursive = true })
    eq(code, 0)
    contains(out, "Format it my way")
end)

local function failing_root(extra: { [string]: string }?)
    local files = {
        [".dev/commands/lint.luau"] = script("lint"),
        ["Cargo.toml"] = manifest("2021"),
        ["src/lib.rs"] = lines("#[derive(Debug, Clone)]", "pub struct A;", ""),
        ["src/doc.luau"] = lines("---Add a thing", "local function add() end", ""),
    }
    for name, text in pairs(extra or {}) do
        files[name] = text
    end
    return support.sandbox(files, {})
end

local function lint_with(words: { string }, extra: { [string]: string }?): (string, number?)
    local root = failing_root(extra)
    local args = { "lint" }
    for _, word in ipairs(words) do
        args[#args + 1] = word
    end
    local out, code = support.dev(root, args)
    fs.remove(root, { recursive = true })
    return out, code
end

test("--only runs the named check alone", function()
    local out, code = lint_with({ "--only", "derive-order" })

    eq(code, 1)
    contains(out, "src/lib.rs:1: derive list out of order")
    contains(out, "These checks failed: derive order.")
    ok(not out:find("edition is", 1, true), out)
    ok(not out:find("a doc summary must end", 1, true), out)
end)

test("--only runs every check of a named category", function()
    local out, code = lint_with({ "--only", "rust" })

    eq(code, 1)
    contains(out, "Cargo.toml: edition is '2021', want 2024")
    contains(out, "src/lib.rs:1: derive list out of order")
    contains(out, "These checks failed: manifests, derive order.")
    ok(not out:find("a doc summary must end", 1, true), out)
end)

test("a skipped word stays out even when only names it or its category", function()
    local named, named_code = lint_with({
        "--only",
        "manifests",
        "--only",
        "derive-order",
        "--skip",
        "derive-order",
    })
    eq(named_code, 1)
    contains(named, "These checks failed: manifests.")
    ok(not named:find("derive list out of order", 1, true), named)

    local category, category_code = lint_with({ "--only", "rust", "--skip", "manifests" })
    eq(category_code, 1)
    contains(category, "These checks failed: derive order.")
    ok(not category:find("edition is", 1, true), category)
end)

test("an unknown word exits 2 and names the words of the table", function()
    local out, code = lint_with({ "--only", "nosuchword" })
    eq(code, 2)
    contains(out, "nosuchword")
    contains(out, "cargo-clippy")
    contains(out, "luau-summaries")

    local skip_out, skip_code = lint_with({ "--skip", "nosuchword" })
    eq(skip_code, 2)
    contains(skip_out, "derive-order")
end)

test("a selection with no check exits 2", function()
    local out, code = lint_with({ "--only", "deny", "--skip", "deny" })

    eq(code, 2)
    contains(out, "The selection leaves no check to run.")
    ok(not out:find("These checks failed", 1, true), out)
end)

local function rows_of(out: string): { string }
    local rows = {}
    for line in out:gmatch("[^\n]+") do
        if line:find("%s+light%s+%a+$") or line:find("%s+heavy%s+%a+$") then
            rows[#rows + 1] = line
        end
    end
    return rows
end

test("--list prints one row per check and runs none", function()
    local out, code = lint_with({ "--list" })

    -- Expect a clean exit though the project fails every check, and one row per check
    eq(code, 0)
    local rows = rows_of(out)
    eq(#rows, #rust.checks())
    ok(rows[1]:find("^fmt%s+tools%s+light%s+tree$"), rows[1])
    ok(rows[4]:find("^cargo%-clippy%s+clippy%s+heavy%s+tree$"), rows[4])
    ok(rows[#rows]:find("^standalone%-shell%s+shell%s+light%s+tree$"), rows[#rows])
    ok(not out:find("These checks failed", 1, true), out)
    ok(not out:find("derive list out of order", 1, true), out)
end)

test("--list beside a selection prints the selected checks", function()
    local out, code = lint_with({ "--list", "--only", "rust", "--skip", "unsafe" })

    -- Expect the rust checks bar unsafe, in run order, and no other check
    eq(code, 0)
    local words = {}
    for _, row in ipairs(rows_of(out)) do
        words[#words + 1] = row:match("^(%S+)")
    end
    eq(words, {
        "manifests",
        "derive-order",
        "module-docs",
        "cfg-imports",
        "getters",
        "doc-headings",
    })
    ok(not out:find("fmt", 1, true), out)
end)

test("--explain prints the description and the tools of a check", function()
    local fixed, fixed_code = lint_with({ "--explain", "luau-summaries" })
    eq(fixed_code, 0)
    contains(fixed, "luau-summaries\n")
    contains(fixed, "category: lua")
    contains(fixed, "description: Require a period at the end of a Luau doc summary")
    contains(fixed, "tools: none")
    contains(fixed, "fix: dev fmt")

    -- Expect every tool of a check, and no fix line for a check that declares none
    local deny, deny_code = lint_with({ "--explain", "deny" })
    eq(deny_code, 0)
    contains(deny, "tools: cargo, cargo-deny")
    ok(not deny:find("fix:", 1, true), deny)
end)

test("--explain lists the checks of a category", function()
    local out, code = lint_with({ "--explain", "ast-grep" })

    eq(code, 0)
    contains(out, "ast-grep: 3 checks")
    for _, word in ipairs({ "ast-grep-scan", "ast-grep-test", "ast-grep-rule-ids" }) do
        contains(out, word)
    end
    ok(not out:find("derive-order", 1, true), out)
end)

test("--explain with an unknown word exits 2 and names the words", function()
    local out, code = lint_with({ "--explain", "nosuchword" })

    eq(code, 2)
    contains(out, "nosuchword")
    contains(out, "luau-summaries")
end)

test("--explain prints no description for a project check that declares none", function()
    -- Give the project one check with no description
    local module = lines(
        "--!strict",
        "return {",
        '    { word = "mine-one", category = "mine", run = function(lint: any, ctx: any) end },',
        "}",
        ""
    )
    local out, code = lint_with(
        { "--explain", "mine-one" },
        { [".dev/project/lint.luau"] = module }
    )

    -- Expect the category and the words for a missing description
    eq(code, 0)
    contains(out, "category: mine")
    contains(out, "description: no description")

    -- Expect the hook of a function module to describe itself
    local hook = lines("--!strict", "return function(lint: any, ctx: any)", "end", "")
    local hooked, hooked_code = lint_with(
        { "--explain", "hook" },
        { [".dev/project/lint.luau"] = hook }
    )
    eq(hooked_code, 0)
    contains(hooked, "category: project")
    ok(not hooked:find("no description", 1, true), hooked)
end)

test("--explain prints the description and the fix a project check declares", function()
    -- Give the project one check with a description and a fix
    local module = lines(
        "--!strict",
        "return {",
        "    {",
        '        word = "mine-one",',
        '        category = "mine",',
        '        description = "Check what is mine",',
        '        fix = "dev mine",',
        "        run = function(lint: any, ctx: any) end,",
        "    },",
        "}",
        ""
    )
    local out, code = lint_with(
        { "--explain", "mine-one" },
        { [".dev/project/lint.luau"] = module }
    )

    -- Expect both lines to reach the output
    eq(code, 0)
    contains(out, "description: Check what is mine")
    contains(out, "fix: dev mine")
end)

test("list and explain run here under an agent name", function()
    -- Expect each flag to print its answer on this machine with an agent name set
    for _, words in ipairs({ { "--list" }, { "--explain", "fmt" } }) do
        local root = failing_root()
        local args = { "lint" }
        for _, word in ipairs(words) do
            args[#args + 1] = word
        end
        local out, code = support.dev(root, args, { env = { DEV_AGENT = "dev/implementer/x" } })
        fs.remove(root, { recursive = true })
        eq(code, 0)
        contains(out, "fmt")
        ok(not out:find("ci run", 1, true), out)
    end
end)

test("every check of the rust set declares a description", function()
    for _, check in ipairs(rust.checks()) do
        eq(type(check.description), "string")
        ok(check.description ~= "", `{check.word} has an empty description`)
    end
    eq(rust.project_checks(function() end)[1].description ~= nil, true)
end)

test("every check of the rust set declares what it judges and a files check its globs", function()
    for _, check in ipairs(rust.checks()) do
        ok(check.judges == "tree" or check.judges == "files", `{check.word} declares no judges`)
        eq(check.judges == "files", check.globs ~= nil and #check.globs > 0)
    end
end)

test("a path narrows the file checks to the files under it", function()
    -- Lint one file, which holds a derive error beside a wrong edition and a bare summary elsewhere
    local file_out, file_code = lint_with({ "src/lib.rs" })
    eq(file_code, 1)
    contains(file_out, "src/lib.rs:1: derive list out of order")
    contains(file_out, "derive order.")
    ok(not file_out:find("edition is", 1, true), file_out)
    ok(not file_out:find("a doc summary must end", 1, true), file_out)

    -- Lint the folder, which adds the bare summary of its other file and still not the manifest
    local dir_out, dir_code = lint_with({ "src" })
    eq(dir_code, 1)
    contains(dir_out, "src/lib.rs:1: derive list out of order")
    contains(dir_out, "src/doc.luau:1: a doc summary must end in a period, add one")
    ok(not dir_out:find("edition is", 1, true), dir_out)

    -- Lint the manifest alone by its absolute path inside the project
    local root = failing_root()
    local abs_out, abs_code = support.dev(root, { "lint", `{root}/Cargo.toml` })
    fs.remove(root, { recursive = true })
    eq(abs_code, 1)
    contains(abs_out, "Cargo.toml: edition is '2021', want 2024")
    ok(not abs_out:find("derive list out of order", 1, true), abs_out)
end)

test("a path names the checks it left out", function()
    local out, code = lint_with({ "src/lib.rs" })
    eq(code, 1)
    contains(
        out,
        "A path leaves out the tree and change checks: fmt, cargo-clippy, cargo-clippy-release, "
            .. "ast-grep-test, ast-grep-rule-ids, sort, deny, standalone-shell.\n"
    )
    ok(not out:find("on request", 1, true), out)
end)

test("a tree or change check named beside a path is a usage error", function()
    -- Name a tree check beside a path
    local out, code = lint_with({ "--only", "fmt", "src" })
    eq(code, 2)
    contains(
        out,
        "The check fmt judges the tree and cannot run beside a path. Run it with no path."
    )

    -- Name a change check of the project beside a path
    local module = lines(
        "--!strict",
        "return {",
        '    { word = "mine-change", category = "mine", judges = "change",',
        "      run = function(lint: any, ctx: any) end },",
        "}",
        ""
    )
    local change_out, change_code = lint_with(
        { "--only", "mine-change", "src" },
        { [".dev/project/lint.luau"] = module }
    )
    eq(change_code, 2)
    contains(change_out, "The check mine-change judges the change and cannot run beside a path.")

    -- Name a category of tree checks alone, which leaves no files check
    local tree_out, tree_code = lint_with({ "--only", "clippy", "src" })
    eq(tree_code, 2)
    contains(tree_out, "The paths leave no check to run")
end)

test("a path outside the project exits 2", function()
    for _, given in ipairs({ "nope", "../elsewhere", "src/../../elsewhere", "/etc" }) do
        local out, code = lint_with({ given })
        eq(code, 2)
        contains(out, `The path {given} is no file or folder of the project.`)
        ok(not out:find("These checks failed", 1, true), out)
    end
end)

test("list shows what each check judges", function()
    -- Expect each row to end in what the check judges, files checks and tree checks alike
    local out, code = lint_with({ "--list" })
    eq(code, 0)
    local judged: { [string]: string } = {}
    for _, row in ipairs(rows_of(out)) do
        local word, judges = row:match("^(%S+).-(%a+)$")
        judged[word] = judges
    end
    eq(judged["fmt"], "tree")
    eq(judged["stylua"], "files")
    eq(judged["derive-order"], "files")
    eq(judged["cargo-clippy"], "tree")
    eq(judged["prose"], "files")

    -- Expect a project check to list what it declares, and a change check to appear beside paths
    local module = lines(
        "--!strict",
        "return {",
        '    { word = "mine-change", category = "mine", judges = "change",',
        "      run = function(lint: any, ctx: any) end },",
        '    { word = "mine-bare", category = "mine", run = function(lint: any, ctx: any) end },',
        "}",
        ""
    )
    local mine_out = lint_with(
        { "--list", "--only", "mine" },
        { [".dev/project/lint.luau"] = module }
    )
    local rows = rows_of(mine_out)
    ok(rows[1]:find("^mine%-change%s+mine%s+light%s+change$"), rows[1])
    ok(rows[2]:find("^mine%-bare%s+mine%s+light%s+tree$"), rows[2])
end)

local function change_project(body: string): string
    -- Make a project whose last commit holds the sources, and whose project check prints the change
    local module = lines(
        "--!strict",
        "return {",
        '    { word = "mine-change", category = "mine", judges = "change",',
        "      run = function(lint: any, ctx: any)",
        body,
        "      end },",
        "}",
        ""
    )
    return failing_root({ [".dev/project/lint.luau"] = module })
end

test("a change check judges the working copy change by default", function()
    -- Commit the sources, so the change holds each file
    local root = change_project(
        lines(
            '        local found = ctx.change and table.concat(ctx.change.files, ",") or "none"',
            '        lint:fail("mine-change", "files " .. found)',
            '        local diff = ctx.change and ctx.change.diff or ""',
            '        lint:fail("mine-change", "diff " .. (diff:match("%+pub struct A;") or "none"))'
        )
    )
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")

    -- Expect the check to read the files and the patch of HEAD
    local out, code = support.dev(root, { "lint", "--only", "mine-change" })
    eq(code, 1)
    contains(out, "src/lib.rs")
    contains(out, "Cargo.toml")
    contains(out, "diff +pub struct A;")

    -- Expect a path to leave the change check out and run no change read
    local narrowed, narrowed_code = support.dev(root, { "lint", "src/lib.rs" })
    fs.remove(root, { recursive = true })
    eq(narrowed_code, 1)
    contains(narrowed, "mine-change")
    ok(not narrowed:find("files ", 1, true), narrowed)
end)

local function rev_project(): string
    -- Make a project whose change check prints the files and whether the diff adds a struct
    return change_project(
        lines(
            '        local found = ctx.change and table.concat(ctx.change.files, ",") or "none"',
            '        lint:fail("mine-change", "files " .. found)',
            '        local diff = ctx.change and ctx.change.diff or ""',
            '        lint:fail("mine-change", "diff " .. (diff:match("%+pub struct (B);") or "none"))'
        )
    )
end

local REV_WORDS = { "lint", "--only", "mine-change", "--only", "luau-summaries" }

local function with_rev(rev: string): { string }
    local args = table.clone(REV_WORDS)
    args[#args + 1] = "--rev"
    args[#args + 1] = rev
    return args
end

local FIXED_DOC = lines("---Add a thing.", "local function add() end", "")

test("rev reads the files and the diff of a git commit", function()
    -- Commit the sources, then add a struct in a second commit, and fix the doc in the tree only
    local root = rev_project()
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")
    assert(
        fs.write(
            root .. "/src/lib.rs",
            lines("#[derive(Clone, Debug)]", "pub struct A;", "pub struct B;", "")
        )
    )
    support.git(root, "commit", "-q", "-a", "-m", "second")
    assert(fs.write(root .. "/src/doc.luau", FIXED_DOC))

    -- Expect the change checks to get the diff of the first commit, which holds no struct B
    local out, code = support.dev(root, with_rev("HEAD~1"))
    eq(code, 1)
    contains(
        out,
        "files .dev/commands/lint.luau,.dev/project/lint.luau,Cargo.toml,src/doc.luau,src/lib.rs"
    )
    contains(out, "diff none")

    -- Expect the files checks to read the bare summary the commit holds, not the fixed tree
    contains(out, "src/doc.luau:1: a doc summary must end in a period, add one")
    local tree_out, tree_code = support.dev(root, { "lint", "--only", "luau-summaries" })
    eq(tree_code, 0)
    ok(not tree_out:find("a doc summary must end", 1, true), tree_out)

    -- Expect the second commit to hold the struct in its diff and only the file it touches
    local second, second_code = support.dev(root, with_rev("HEAD"))
    fs.remove(root, { recursive = true })
    eq(second_code, 1)
    contains(second, "files src/lib.rs\n")
    contains(second, "diff B\n")
    ok(not second:find("a doc summary must end", 1, true), second)
end)

test("rev reads the files and the diff of a git range", function()
    -- Commit three times, leaving the manifest to the first commit and the doc to the last
    local root = rev_project()
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")
    assert(
        fs.write(
            root .. "/src/lib.rs",
            lines("#[derive(Clone, Debug)]", "pub struct A;", "pub struct B;", "")
        )
    )
    support.git(root, "commit", "-q", "-a", "-m", "second")
    assert(fs.write(root .. "/src/doc.luau", lines("---Add more", "local function add() end", "")))
    support.git(root, "commit", "-q", "-a", "-m", "third")
    assert(fs.write(root .. "/src/doc.luau", FIXED_DOC))

    -- Expect the range to hold the files and the patch of the last two commits and not the first
    local out, code = support.dev(root, with_rev("HEAD~2..HEAD"))
    fs.remove(root, { recursive = true })
    eq(code, 1)
    contains(out, "files src/doc.luau,src/lib.rs\n")
    ok(not out:find("Cargo.toml", 1, true), out)
    contains(out, "diff B\n")
    contains(out, "src/doc.luau:1: a doc summary must end in a period, add one")
end)

test("rev reads the files and the diff of a jj revset", function()
    -- Leave the case out where jj is missing
    if not support.has_tool("jj") then
        print("skip - jj is not installed")
        return
    end

    -- Commit the sources with jj and then fix the doc in the working copy only
    local root = rev_project()
    support.quietly({ "jj", "git", "init", root }, support.JJ_IDENT)
    support.quietly({ "jj", "-R", root, "commit", "-m", "base" }, support.JJ_IDENT)
    assert(fs.write(root .. "/src/doc.luau", FIXED_DOC))

    -- Expect the change checks to get the files of the revset and the files checks its content
    local out, code = support.dev(root, with_rev("@-"), { env = support.JJ_IDENT })
    fs.remove(root, { recursive = true })
    eq(code, 1)
    contains(out, "Cargo.toml,src/doc.luau,src/lib.rs")
    contains(out, "diff none")
    contains(out, "src/doc.luau:1: a doc summary must end in a period, add one")
end)

test("a tree check named beside rev is a usage error", function()
    local root = rev_project()
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")

    -- Name a tree check, and a category that leaves nothing but tree checks
    local out, code = support.dev(root, { "lint", "--only", "fmt", "--rev", "HEAD" })
    eq(code, 2)
    contains(
        out,
        "The check fmt judges the tree and cannot run beside --rev. Run it with no --rev."
    )
    local tree_out, tree_code = support.dev(root, { "lint", "--only", "clippy", "--rev", "HEAD" })
    fs.remove(root, { recursive = true })
    eq(tree_code, 2)
    contains(tree_out, "The revision leaves no check to run")
end)

test("a path beside rev is a usage error", function()
    local root = rev_project()
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")
    local out, code = support.dev(root, { "lint", "--rev", "HEAD", "src" })
    fs.remove(root, { recursive = true })
    eq(code, 2)
    contains(out, "A path cannot run beside --rev.")
    ok(not out:find("These checks failed", 1, true), out)
end)

test("a rev that cannot be read exits 2", function()
    -- Name a commit that does not exist, and a project that has no history
    local root = rev_project()
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")
    local out, code = support.dev(root, with_rev("nosuchrev"))
    eq(code, 2)
    contains(out, "The revision nosuchrev cannot be read")
    fs.remove(root, { recursive = true })
    local bare = rev_project()
    local bare_out, bare_code = support.dev(bare, with_rev("HEAD"))
    fs.remove(bare, { recursive = true })
    eq(bare_code, 2)
    contains(bare_out, "the project has no history")
end)

test("rev exits 2 when a tool check would read a file that differs from the revision", function()
    -- Commit the sources and change one in the working tree
    local root = rev_project()
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")
    assert(fs.write(root .. "/src/lib.rs", lines("#[derive(Clone, Debug)]", "pub struct A;", "")))

    -- Expect the derive check, which reads the tree with ripgrep, to refuse and name the file
    local out, code = support.dev(root, { "lint", "--only", "derive-order", "--rev", "HEAD" })
    fs.remove(root, { recursive = true })
    eq(code, 2)
    contains(out, "The file src/lib.rs differs between HEAD and the working tree")
    ok(not out:find("These checks failed", 1, true), out)
end)

test("rev runs a tool check when the working tree matches the revision", function()
    -- Commit the sources and leave the tree as committed
    local root = rev_project()
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")

    -- Expect the derive check to end as it does with no revision, with no refusal
    local out, code = support.dev(root, { "lint", "--only", "derive-order", "--rev", "HEAD" })
    local _, tree_code = support.dev(root, { "lint", "--only", "derive-order" })
    fs.remove(root, { recursive = true })
    eq(code, tree_code)
    ok(not out:find("differs between", 1, true), out)
end)

test("rev names the tree checks it leaves out", function()
    -- Name a category that holds both tree checks and files checks
    local root = rev_project()
    support.git(root, "init", "-q", "-b", "master")
    support.git(root, "add", "-A")
    support.git(root, "commit", "-q", "-m", "base")
    local out = support.dev(root, { "lint", "--only", "tools", "--rev", "HEAD" })
    fs.remove(root, { recursive = true })
    contains(out, "The revision leaves out the tree checks:")
end)

test("a project with no history leaves the change checks out and names them", function()
    local root = change_project('        lint:fail("mine-change", "ran")')
    local out, code = support.dev(root, { "lint", "--only", "mine-change" })
    fs.remove(root, { recursive = true })
    eq(code, 0)
    contains(out, "The change checks are left out: mine-change.")
    contains(out, "the project has no history")
    ok(not out:find("These checks failed", 1, true), out)
end)

test("a path over a Luau file starts no tool of the checks it left out", function()
    -- Lint a Luau file under an agent name with stub cargo and ast-grep tools on the path
    local root = support.sandbox({
        [".dev/commands/lint.luau"] = script("lint"),
        ["Cargo.toml"] = manifest("2024"),
        ["src/doc.luau"] = lines("---Add a thing", "local function add() end", ""),
    }, { "cargo", "ast-grep", "stylua", "luau-analyze", "yq" })
    local out, code = support.dev(
        root,
        { "lint", "src/doc.luau" },
        { env = { DEV_AGENT = "dev/implementer/x" } }
    )
    fs.remove(root, { recursive = true })

    -- Expect the file check to fail here, and neither a ci run nor a stub tool to start
    eq(code, 1)
    contains(out, "src/doc.luau:1: a doc summary must end in a period, add one")
    for _, tool in ipairs({ "cargo", "ast-grep", "stylua", "luau-analyze", "yq" }) do
        ok(not out:find(`{tool} `, 1, true), out)
    end
end)

test("the skip words are the words of the table and no second list exists", function()
    -- A project that still sets [lint] skip and reads ctx.skip gets no second vocabulary
    local hook = lines(
        "--!strict",
        "return function(lint: any, ctx: any)",
        '    lint:step("hook ran")',
        "    if ctx.skip ~= nil then",
        '        lint:fail("hook", "ctx.skip is set")',
        "    end",
        "end",
        ""
    )
    local extra = {
        [".dev/project/lint.luau"] = hook,
        [".dev/config.toml"] = lines("[lint]", 'skip = ["derive-order"]', ""),
    }

    -- Expect a word the config lists to be refused as an unknown flag word
    local refused, refused_code = lint_with({ "--skip", "wasm-stamp" }, extra)
    eq(refused_code, 2)
    contains(refused, "wasm-stamp")

    -- Expect the config to skip nothing and the hook to get no skip map
    local out, code = lint_with({ "--only", "rust", "--only", "hook" }, extra)
    eq(code, 1)
    contains(out, "src/lib.rs:1: derive list out of order")
    contains(out, "> hook ran")
    ok(not out:find("ctx.skip is set", 1, true), out)
end)

test("the long help of lint lists the words of the table by category", function()
    local root = failing_root()
    local help, help_code = support.dev(root, { "lint", "--help" })
    fs.remove(root, { recursive = true })
    eq(help_code, 0)
    for _, word in ipairs({ "--only", "--skip", "tools:", "fmt,", "stylua,", "luau-analyze," }) do
        contains(help, word)
    end
    for _, word in ipairs({ "cargo-clippy", "ast-grep-scan", "sort,", "deny" }) do
        contains(help, word)
    end
end)

local LIST_MODULE = lines(
    "--!strict",
    "return {",
    "    {",
    '        word = "mine-one",',
    '        category = "mine",',
    "        run = function(lint: any, ctx: any)",
    '            lint:step("mine one ran")',
    "        end,",
    "    },",
    "    {",
    '        word = "mine-two",',
    '        category = "mine",',
    "        run = function(lint: any, ctx: any)",
    '            lint:step("mine two ran")',
    '            lint:fail("mine two", "two found a problem")',
    "        end,",
    "    },",
    "}",
    ""
)

test("a project module that returns a list adds its checks to the table", function()
    -- Give the project a module that lists two checks
    local extra = { [".dev/project/lint.luau"] = LIST_MODULE }

    -- Expect each check to run alone by its word, and both by their category
    local one, one_code = lint_with({ "--only", "mine-one" }, extra)
    eq(one_code, 0)
    contains(one, "> mine one ran")
    ok(not one:find("mine two ran", 1, true), one)
    local two, two_code = lint_with({ "--only", "mine-two" }, extra)
    eq(two_code, 1)
    contains(two, "two found a problem")
    contains(two, "These checks failed: mine two.")
    local both, both_code = lint_with({ "--only", "mine" }, extra)
    eq(both_code, 1)
    contains(both, "> mine one ran")
    contains(both, "> mine two ran")

    -- Expect a skip to leave one out while the built-in category still runs
    local mixed, mixed_code =
        lint_with({ "--only", "rust", "--only", "mine", "--skip", "mine-two" }, extra)
    eq(mixed_code, 1)
    contains(mixed, "> mine one ran")
    contains(mixed, "These checks failed: manifests, derive order.")
    ok(not mixed:find("mine two ran", 1, true), mixed)

    -- Expect the help to list the words under their category
    local root = failing_root(extra)
    local help, help_code = support.dev(root, { "lint", "--help" })
    fs.remove(root, { recursive = true })
    eq(help_code, 0)
    contains(help, "- mine: mine-one, mine-two")
end)

test("a project module that returns a function runs as one check under one word", function()
    -- Give the project a module that returns one function
    local hook = lines(
        "--!strict",
        "return function(lint: any, ctx: any)",
        '    lint:step("hook ran")',
        "end",
        ""
    )
    local extra = { [".dev/project/lint.luau"] = hook }

    -- Expect the word hook and its category project to pick it alone
    local named, named_code = lint_with({ "--only", "hook" }, extra)
    eq(named_code, 0)
    contains(named, "> hook ran")
    local category, category_code = lint_with({ "--only", "project" }, extra)
    eq(category_code, 0)
    contains(category, "> hook ran")

    -- Expect a skip to leave it out and the help to list it
    local skipped, skipped_code = lint_with({ "--only", "rust", "--skip", "hook" }, extra)
    eq(skipped_code, 1)
    ok(not skipped:find("hook ran", 1, true), skipped)
    local root = failing_root(extra)
    local help, help_code = support.dev(root, { "lint", "--help" })
    fs.remove(root, { recursive = true })
    eq(help_code, 0)
    contains(help, "- project: hook")
end)

test("a table that holds a word twice does not load", function()
    local function check(word: string, category: string): string
        return `\{ word = "{word}", category = "{category}", run = function() end },`
    end
    local function module(...: string): string
        return lines("--!strict", "return {", table.concat({ ... }, "\n"), "}", "")
    end

    -- Expect each module to stop the command and its error to name the word
    local cases = {
        { word = "derive-order", text = module(check("derive-order", "mine")) },
        { word = "mine-one", text = module(check("mine-one", "mine"), check("mine-one", "mine")) },
        { word = "rust", text = module(check("rust", "mine")) },
        { word = "fmt", text = module(check("mine-one", "fmt")) },
    }
    for _, case in ipairs(cases) do
        local out, code = lint_with({}, { [".dev/project/lint.luau"] = case.text })
        eq(code, 1)
        contains(out, `The word {case.word} names`)
        ok(not out:find("These checks failed", 1, true), out)
    end
end)

test("only clippy is heavy in the rust set", function()
    -- Collect the words of the heavy checks, and find cargo deny
    local heavy, deny = {}, nil
    for _, check in ipairs(rust.checks()) do
        if lintset.is_heavy(check) then
            heavy[#heavy + 1] = check.word
        end
        if check.word == "deny" then
            deny = check
        end
    end

    -- Expect clippy and its release run to be the only heavy checks, and cargo deny light
    eq(heavy, { "cargo-clippy", "cargo-clippy-release" })
    eq(lintset.is_heavy(deny), false)
    eq(deny.needs[2].binary, "cargo-deny")
end)

test("the checks that search with rg declare it as a tool they need", function()
    -- Gather the tools each check names, by word
    local tools = {}
    for _, check in ipairs(rust.checks()) do
        tools[check.word] = {}
        for _, need in ipairs(check.needs or {}) do
            table.insert(tools[check.word], need.binary)
        end
    end

    -- Expect the checks that start rg, yq or ast-grep to say so
    for _, word in ipairs({ "derive-order", "getters", "doc-headings", "unsafe" }) do
        ok(table.find(tools[word], "rg"), `{word} lacks rg`)
    end
    ok(table.find(tools.unsafe, "yq"), "unsafe lacks yq")
    ok(table.find(tools.manifests, "yq"), "manifests lacks yq")
    ok(table.find(tools["luau-annotations"], "rg"), "luau-annotations lacks rg")
    ok(table.find(tools["ast-grep-scan"], "ast-grep"), "ast-grep-scan lacks ast-grep")
    ok(table.find(tools["ast-grep-test"], "ast-grep"), "ast-grep-test lacks ast-grep")
end)

local NEEDY_MODULE = lines(
    "--!strict",
    "return {",
    "    {",
    '        word = "mine-one",',
    '        category = "mine",',
    '        needs = { { binary = "dev-no-such-tool", hint = "Install it from nowhere." } },',
    "        run = function(lint: any, ctx: any)",
    '            lint:step("mine one ran")',
    "        end,",
    "    },",
    "}",
    ""
)

local function needy_run(ci: string): (string, number?)
    local root = failing_root({ [".dev/project/lint.luau"] = NEEDY_MODULE })
    local out, code = support.dev(root, { "lint", "--only", "mine-one" }, { env = { CI = ci } })
    fs.remove(root, { recursive = true })
    return out, code
end

local function applies_to(word: string, files: { string }, report: string?): boolean
    local state = {
        lint = {
            report = report,
            dev_lua = function()
                return files
            end,
        },
    }
    for _, check in ipairs(rust.checks()) do
        if check.word == word then
            return check.applies(state)
        end
    end
    error(`no check {word}`)
end

test("stylua and luau-analyze apply only when the repo holds the .dev Lua they read", function()
    -- Expect neither check to apply with no .dev Lua, and stylua alone with a .lua file
    eq(applies_to("stylua", {}), false)
    eq(applies_to("luau-analyze", {}), false)
    eq(applies_to("stylua", { ".dev/a.lua" }), true)
    eq(applies_to("luau-analyze", { ".dev/a.lua" }), false)

    -- Expect both with a .luau file, and no analysis in a report run
    eq(applies_to("stylua", { ".dev/a.luau" }), true)
    eq(applies_to("luau-analyze", { ".dev/a.luau" }), true)
    eq(applies_to("luau-analyze", { ".dev/a.luau" }, "report.toml"), false)
end)

local function ci_stylua_run(ignore: string?): (string, number?)
    -- Put only rg on the path, so the file listing works and stylua is missing
    local files = if ignore then { [".dev/lint-ignore"] = ignore } else {}
    local root = failing_root(files)
    assert(fs.symlink(assert(os.which("rg")), `{root}/bin/rg`))
    local env = { CI = "1", PATH = `{root}/bin` }
    local args = { "lint", "--only", "stylua", "--only", "luau-analyze" }
    local out, code = support.dev(root, args, { env = env })
    fs.remove(root, { recursive = true })
    return out, code
end

test("on ci a repo with no .dev Lua and no stylua on the path passes", function()
    -- Hide the project's own .dev Lua and expect neither tool to be asked for
    local out, code = ci_stylua_run(".dev/commands/**\n")

    eq(code, 0)
    ok(not out:find("not found", 1, true), out)
end)

test("on ci a repo with .dev Lua and no stylua on the path fails naming stylua", function()
    -- Leave the project's own .dev Lua visible, which stylua must then check
    local out, code = ci_stylua_run(nil)

    eq(code, 1)
    contains(out, "Tool stylua not found. The stylua check cannot run.")
end)

test("off ci a selected check with a missing tool goes to ci and does not run", function()
    local out, code = needy_run("")

    eq(code, 0)
    contains(out, "Tool dev-no-such-tool not found. The mine-one check goes to ci.")
    contains(out, "Install it from nowhere.")
    ok(not out:find("mine one ran", 1, true), out)
end)

test("on ci a selected check with a missing tool fails and names the tool", function()
    local out, code = needy_run("1")

    eq(code, 1)
    contains(out, "Tool dev-no-such-tool not found. The mine-one check cannot run.")
    contains(out, "These checks failed: mine-one.")
    ok(not out:find("mine one ran", 1, true), out)
end)

test("a project function is read as one heavy check", function()
    local checks = rust.project_checks(function() end)
    eq(#checks, 1)
    eq(checks[1].word, "hook")
    eq(checks[1].category, "project")
    eq(lintset.is_heavy(checks[1]), true)
end)

test("a project list keeps the weight, tools and caller mark of each check", function()
    local need = { binary = "rg", hint = "Install rg." }
    local checks = rust.project_checks({
        { word = "one", category = "mine", run = function() end, needs = { need }, here = true },
        { word = "two", category = "mine", run = function() end, heavy = true },
    })
    eq(lintset.is_heavy(checks[1]), false)
    eq(lintset.is_here(checks[1]), true)
    eq(checks[1].needs, { need })
    eq(lintset.is_heavy(checks[2]), true)
    eq(lintset.is_here(checks[2]), false)
end)

local PIPELINE = lines("--!strict", 'local ci = require("@ci")', "return ci", "")
local TYPE_ERROR = ".ci/a.luau(2,7): (W000) TypeError: Type mismatch"

type CiRun = {
    ---the files of the project besides the lint command
    files: { [string]: string },
    ---whether the PATH holds the fake ci
    ci: boolean?,
    ---what the stub luau-analyze prints, which also makes it exit 1
    reported: string?,
}

-- Lint the .ci pipelines with a stub luau-analyze, and read back what each tool logged
local function ci_lint(run: CiRun): (string, number?, string)
    -- Lay out the project, with a log both stubs append to
    local files = run.files
    files["update.json"] = ""
    local root = failing_root(files)
    local report = run.reported or ""
    local body = lines(
        "#!/bin/sh",
        `echo "analyze $*" >> {root}/log`,
        'case "$*" in *.ci/*) [ -z "'
            .. report
            .. '" ] || { echo "'
            .. report
            .. '"; exit 1; } ;; esac',
        "exit 0",
        ""
    )
    assert(fs.write(`{root}/bin/luau-analyze`, body))
    assert(os.run({ "chmod", "755", `{root}/bin/luau-analyze` }) == 0, "chmod failed")

    -- Put the fake ci on the path, or only rg and the stub when there is no ci
    local env = { CI = "" }
    if run.ci then
        support.fake_ci(root)
    else
        assert(fs.symlink(assert(os.which("rg")), `{root}/bin/rg`))
        env.PATH = `{root}/bin`
    end
    local out, code = support.dev(root, { "lint", "--only", "luau-analyze" }, { env = env })
    local log = fs.read(`{root}/log`) or ""
    fs.remove(root, { recursive = true })
    return out, code, log
end

test("a ci pipeline with a type error fails lint after ci writes the types", function()
    local out, code, log = ci_lint({
        files = { [".ci/a.luau"] = PIPELINE },
        ci = true,
        reported = TYPE_ERROR,
    })

    -- Expect the step to name its writes, then the analyzer to run after the command
    eq(code, 1)
    contains(out, "> ci project update (rewrites .ci/types/ci.luau and .ci/types/.gitignore, ")
    contains(out, "merges .ci/.luaurc)")
    contains(out, "TypeError: Type mismatch")
    ok(log:find("^project update\nanalyze .-%.ci/a%.luau"), log)
end)

test("a ci pipeline that type checks passes lint after ci writes the types", function()
    local out, code, log = ci_lint({ files = { [".ci/a.luau"] = PIPELINE }, ci = true })

    eq(code, 0)
    ok(not out:find("These checks failed", 1, true), out)
    ok(log:find("^project update\nanalyze "), log)
end)

test("a ci luau file with no ci on path prints one missing tool line", function()
    local out, code, log = ci_lint({
        files = { [".ci/a.luau"] = PIPELINE, [".ci/b.luau"] = PIPELINE },
        reported = TYPE_ERROR,
    })

    -- Expect one line, no failure, and no pipeline handed to the analyzer
    eq(code, 0)
    local line = "Tool ci not found. The ci project update check is skipped."
    local first, last = out:find(line, 1, true)
    ok(first, out)
    ok(not out:find(line, last, true), out)
    ok(not log:find(".ci/", 1, true), log)
end)

test("a repo with no luau under ci never runs the types command", function()
    local out, code, log = ci_lint({
        files = { [".ci/jobs.lua"] = "return {}\n" },
        ci = true,
    })

    -- Expect no ci call at all
    eq(code, 0)
    ok(not log:find("project", 1, true), log)
    ok(not out:find("ci project update", 1, true), out)
end)

test("the generated ci types alone never start the types command", function()
    local _, code, log = ci_lint({
        files = { [".ci/types/ci.luau"] = "return {}\n" },
        ci = true,
    })

    -- Expect no ci call at all, since a types file is no pipeline
    eq(code, 0)
    ok(not log:find("project", 1, true), log)
end)

test("ci project update exiting non-zero fails lint and leaves the pipelines unanalyzed", function()
    local out, code, log = ci_lint({
        files = { [".ci/a.luau"] = PIPELINE, ["rc"] = "3" },
        ci = true,
        reported = TYPE_ERROR,
    })

    -- Expect the exit code in the failure, and no pipeline handed to the analyzer
    eq(code, 1)
    contains(out, "The command `ci project update` exited 3.")
    contains(out, "These checks failed: ci project update.")
    ok(not log:find(".ci/", 1, true), log)
end)

local RUN_ROW = ".dev/project/lint-baseline.toml"

local function runs_row(path: string, count: number): string
    return lines("[[row]]", 'check = "comment runs"', `path = "{path}"`, `count = {count}`, "")
end

local function source(runs: number): string
    local entries = { "fn a() {}" }
    for _ = 1, runs do
        for _, entry in ipairs({ "", "// one", "// two", "// three", "fn b() {}" }) do
            entries[#entries + 1] = entry
        end
    end
    entries[#entries + 1] = ""
    return table.concat(entries, "\n")
end

local function runs_lint(files: { [string]: string }): (string, number?)
    local all = {
        [".dev/commands/lint.luau"] = script("lint"),
        ["Cargo.toml"] = manifest("2024"),
    }
    for name, text in pairs(files) do
        all[name] = text
    end
    local root = support.sandbox(all, {})
    local out, code = support.dev(root, { "lint", "--only", "comment-runs" })
    fs.remove(root, { recursive = true })
    return out, code
end

test("the comment run check is baselined", function()
    -- Expect a file at its row to pass, and a file below its row to pass too
    local at, at_code =
        runs_lint({ ["src/lib.rs"] = source(1), [RUN_ROW] = runs_row("src/lib.rs", 1) })
    eq(at_code, 0, at)
    ok(not at:find("consecutive comment lines", 1, true), at)
    local below, below_code =
        runs_lint({ ["src/lib.rs"] = source(1), [RUN_ROW] = runs_row("src/lib.rs", 2) })
    eq(below_code, 0, below)
    contains(below, "dev baseline prune")

    -- Expect a file above its row to fail and list every run of the file
    local over, over_code =
        runs_lint({ ["src/lib.rs"] = source(2), [RUN_ROW] = runs_row("src/lib.rs", 1) })
    eq(over_code, 1)
    contains(over, "src/lib.rs: 2 hits of the comment runs check, and the baseline allows 1")
    contains(over, "src/lib.rs:3: 3 consecutive comment lines")

    -- Expect a file with a run and no row of its own to fail when another file has a row
    local fresh, fresh_code =
        runs_lint({ ["src/lib.rs"] = source(1), [RUN_ROW] = runs_row("src/old.rs", 1) })
    eq(fresh_code, 1)
    contains(fresh, "src/lib.rs: 1 hits of the comment runs check, and the baseline holds no row")
end)

test("a repo with old comment runs and no row for them passes with one line", function()
    -- Expect a repo with no baseline file to pass and name the count and the adopt command
    local bare, bare_code = runs_lint({ ["src/lib.rs"] = source(2) })
    eq(bare_code, 0, bare)
    contains(bare, "found 2 runs")
    contains(bare, 'dev baseline adopt "comment runs"')
    ok(not bare:find("These checks failed", 1, true), bare)

    -- Expect a baseline with rows of another check only to give the same pass
    local other = lines("[[row]]", 'check = "prose"', 'path = "docs/a.md"', "count = 1", "")
    local rowless, rowless_code = runs_lint({ ["src/lib.rs"] = source(1), [RUN_ROW] = other })
    eq(rowless_code, 0, rowless)
    contains(rowless, 'dev baseline adopt "comment runs"')

    -- Expect a run of two lines, and a numbered list, to pass with nothing printed about runs
    local quiet, quiet_code = runs_lint({
        ["src/lib.rs"] = lines(
            "fn a() {}",
            "",
            "// one",
            "// two",
            "fn b() {}",
            "",
            "// 1. a",
            "// 2. b",
            "// 3. c",
            ""
        ),
    })
    eq(quiet_code, 0, quiet)
    ok(not quiet:find("comment runs check found", 1, true), quiet)
end)

test("dev baseline adopt records the comment runs of a repo with no row for them", function()
    -- Adopt the runs of a file that holds two
    local root = support.sandbox({
        [".dev/commands/lint.luau"] = script("lint"),
        ["Cargo.toml"] = manifest("2024"),
        ["src/lib.rs"] = source(2),
    }, {})
    local out, code = support.dev(
        root,
        { "--local", "baseline", "adopt", "comment runs" },
        { env = { CI = "", DEV_REMOTE = "0" } }
    )
    local rows = fs.read(fs.join(root, RUN_ROW)) or ""
    fs.remove(root, { recursive = true })

    -- Expect the row to hold the file and its count
    eq(code, 0, out)
    contains(rows, 'check = "comment runs"')
    contains(rows, 'path = "src/lib.rs"')
    contains(rows, "count = 2")
end)
